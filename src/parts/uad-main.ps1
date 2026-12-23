
# =============================================================================
#  SECTION M - Help and main dispatch
# =============================================================================
function Show-Help {
    # The help pages keep their own layout: no hanging indent, no indent
    # taken from the text (the layout of the run output, section A).
    $script:UiHang = $false
    Write-Host ($script:ui.Banner + ' UAG-Automated-Deploy.ps1 ' + $script:Version + ' - fleet export, deploy, verify, import ' + $script:ui.Reset)
    Show-Disclaimer
    Write-UiSection 'SYNOPSIS'
    Write-UiText ('One script for the upgrade cycle of a fleet of Omnissa Unified Access Gateway ' +
        'appliances, driven by one workbook: export the running appliances, deploy ' +
        'their replacements with Omnissa''s uagdeploy.ps1, verify them through REST, ' +
        'import the saved configuration, all with resumable runs and one credential ' +
        'prompt per credential. Every mode is in this version.')
    Write-UiText ('Started with no parameter at all on a console, the script asks for what a ' +
        'run needs, one question at a time, and shows the same run as one command ' +
        'line (GUIDED INPUT below).')
    Write-UiSection 'MODES'
    Write-UiText ('Export: per appliance, in parallel (reads only), the backup layout of the UAG ' +
        'Certificate Manager tool: the settings aggregate JSON, the deployable INI with its side files ' +
        '(PEM, XML, .pub), the two interface certificate chains, every public ' +
        'certificate of the inventory, every SAML metadata document, and the ' +
        'appliance''s own Admin UI INI as a record (-NoIni leaves the record out). ' +
        'Never a private key or PFX.')
    Write-UiText ('Verify: per appliance, in parallel (reads only), the REST checks behind ' +
        '"deployed": the stats answer, uagVersion against the OVA release of the ' +
        'row''s INI (or -ExpectRelease, which replaces it for every row), every ' +
        'expected edge service RUNNING on two ' +
        'reads, quiesceMode as the INI intends, the health URL answering 200 (503 ' +
        'while quiesced), the VM in vCenter (with -VCenterCredential) and the applied ' +
        'configuration against the INI, key by key. See VERIFICATION below.')
    Write-UiText ('Import: one appliance at a time, CHANGES LIVE APPLIANCES, dry run unless ' +
        '-Apply. The source is an Export run (-FromRun) or a folder of <Name>.json ' +
        'files (-JsonFolder). Per appliance: the full backup of Export, the identity ' +
        'match, the admin SAML guard, the aggregate PUT with its response check, the ' +
        'settle poll, the read-back diff, then the side objects the aggregate omits, ' +
        'each read back: the ssh keys through /v1/config/system and the auth-method ' +
        'objects the export saved. See IMPORT below.')
    Write-UiText ('Deploy: Omnissa''s uagdeploy.ps1 once per INI named in the workbook, CREATES ' +
        'VIRTUAL MACHINES, dry run unless -Apply. Before anything starts: every INI ' +
        'parsed the way the module parses it and refused on the layouts known to ' +
        'fail on an appliance, the VM name looked up in vCenter, the addresses ' +
        'probed, the passwords captured once and checked against the module''s ' +
        'policy. Then, per appliance: the child under a transcript, the anchored ' +
        'success line, the wait for the new appliance''s admin API (a browser login ' +
        'on it when its INI turns admin SAML on) and the seven checks of Verify. See ' +
        'DEPLOY below.')
    Write-UiText ('Cycle: the upgrade of a fleet in one run, block by block, CREATES ' +
        'VIRTUAL MACHINES, CHANGES LIVE APPLIANCES and MOVES TRAFFIC, dry run unless ' +
        '-Apply. Per row, the appliance at Fqdn is replaced by the one its IniFile ' +
        'describes: the full export of the old appliance (the record and the ' +
        'rollback), the deploy and the seven checks of the new one, the export ' +
        'imported into it with -ImportAfterDeploy, a second verification, then the ' +
        'cut-over by quiesce (the new appliance into service, the old one out of ' +
        'the pool) unless -ManualCutover, or with -InPlace the shutdown of the old ' +
        'appliance and the new one on its addresses. The rows sharing a Pair value ' +
        'form a block and are replaced together; blocks run one after the other in ' +
        'Order. See CYCLE, CUT-OVER and BLOCKS AND ORDER below.')
    Write-UiSection 'GUIDED INPUT'
    Write-UiText ('Run with no parameter at all on a console (or with -Guide), the script walks ' +
        'through a run, one question at a time: the mode, from a numbered list; the ' +
        'workbook; the output folder; for Export whether the export becomes the ' +
        'baseline of each appliance (yes/no: only the whole word yes keeps it); ' +
        'for Import the source; for Deploy and Cycle ' +
        'the uagdeploy.ps1, the OVA of the new appliances and the folder of the INI ' +
        'files; for Cycle whether the appliances are replaced in place or side by ' +
        'side, whether the old VMs are renamed (in place only), whether the export ' +
        'is imported after the deploy and whether the retirement checklist is ' +
        'printed; then the rows to run (since 0.11.9 exactly the rows chosen, as ' +
        '-Pick takes them; the command line writes -Only with their names, or ' +
        '-Pick when -Only would select more, such as a row sharing the INI of ' +
        'a row chosen); for Verify, when a selected row names an ' +
        'IniFile, the folder of the INI files. Enter takes the value shown in ' +
        'brackets. A value given on the command line is never asked for. The walk ' +
        'asks nothing about the browser of the sign-ins (one browser for the whole ' +
        'run is opt-in: -SharedBrowserProfile) or about the way into service of a ' +
        'Deploy (an apply asks its own one question when a row boots quiesced).')
    Write-UiText ('The walk then prints the same run as one command line (To repeat this run ' +
        'without questions:), never with a password or a credential in it, and shows ' +
        'the dry run. When the dry run asked for more (the OVA, the vCenter, a ' +
        'Workspace ONE Intelligence credentials file), it prints the line again ' +
        'with those answers (With the answers of the dry run ...): an OVA answered ' +
        'for the rows without a source stays out of it unless every row lacked ' +
        'one (-OvaPath would replace the source of every row), and the heading ' +
        'names what a repeat still asks for; a note says the placement answers ' +
        'have no parameter. Then it asks Run it now? (yes/no): the whole word ' +
        'yes goes on in the same process, with the confirmation phrase as always; ' +
        'anything else ends the run as a dry run.')
    Write-UiText ('Outside the walk the script asks only for a value the mode needs and the ' +
        'command line lacks: the mode, the workbook, the uagdeploy.ps1, the OVA when ' +
        'an INI has no source, the vCenter when an INI has no target, the placement ' +
        'of a new appliance, the Workspace ONE Intelligence credentials file, the ' +
        'credential of each vCenter Server when a run names two or more, and the ' +
        'question before a hard power-off.')
    Write-UiText ('A path question takes a typed path, Enter for the value in brackets, or ? ' +
        'for a Browse window (Windows Forms on Windows, the system dialog on macOS, ' +
        'zenity on Linux when it is installed; where no window can open, a note says ' +
        'so and the path is typed). A list is numbered. A yes or no question shows ' +
        'the answer Enter takes as a capital letter, (Y/n) or (y/N); a question ' +
        'shown with (yes/no) takes the whole word only.')
    Write-UiText ('With no console (a scheduler, a pipe) or with -NoGuide nothing is asked: a ' +
        'missing value is an error naming its parameter, and a hard power-off needs ' +
        '-ForcePowerOff. With no console an apply refuses a row whose child would ' +
        'ask for something (an SNMP community name, a PFX password, the vCenter ' +
        'password of -OvfToolPrompts), unless its child runs in a window of its ' +
        'own with -AllowChildPrompts; the dry run warns. Passwords and credentials ' +
        'keep their own prompts (PASSWORDS AND PROMPTS below).')
    Write-UiSection 'RUN FOLDER'
    Write-UiText ('<OutputRoot>/runs/<yyyyMMdd-HHmmss>-<mode>/ holds manifest.json (what ran, ' +
        'workbook hash, parameters without secrets), state/<Name>.json (one state file ' +
        'per appliance: pending, exported, deployed, verified, imported, ' +
        'importedWithDifferences, done, failed, skipped), export/<Name>/ with ' +
        '<host>-settings-<stamp>.json and .ini, the side files ' +
        '<host>-settings-<stamp>-<Section>-<key>.<ext>, <host>-<Interface>-<stamp>.pem, ' +
        '<host>-<location>-<name>-<stamp>.pem, <host>-SAML-<kind>-<name>-<stamp>.xml ' +
        'and <Name>.adminui-export.ini, plus <host>-authmethod-<method>-<stamp>.json ' +
        'per configured method; deploy/<Name>/ with the transcript of the child and, ' +
        'when the script filled a key of the INI, <vm>.prepared.ini (the INI the ' +
        'child reads); verify/<Name>/ with stats-1.xml, stats-2.xml, ' +
        'quiesce.txt, health.txt and checks.json; import/<Name>/ with backup/ (the ' +
        'full export taken before the PUT), <Name>.put-response.json, ' +
        '<Name>.readback.json, <Name>.diff.txt and the system-* and authmethod-* ' +
        'put and read-back files; results.csv, results.json, run.log and, since ' +
        '0.10.3, summary.txt, console.log and errors.log (OUTPUT and LOGGING ' +
        'below). The folder is restricted to the current user. -Resume <run folder> ' +
        're-reads the state files and skips what is done. Since 0.10.1 every ' +
        'parameter the manifest recorded comes back unless the resume gives it ' +
        'again, in every mode (the switches, the folders, the waits, the logs, ' +
        'the Workspace ONE Intelligence files by name and path and, since ' +
        '0.11.6, the sheet of the workbook, the output folder of Deploy and ' +
        'Cycle, -AllowNewest and the names of the vault secrets), and one note ' +
        'lists them; the passwords and credentials the rest of the run still ' +
        'needs are asked for again, or read from the vault the run named ' +
        '(0.10.4: with no deployment left, no root and no UEM password, and ' +
        'the admin password only for a deployed appliance signed in to with ' +
        'its local admin; since 0.11.6 Export, Verify and Import read the ' +
        'local admin only for a row still to do). A vault secret of the run ' +
        'this computer cannot read is named in a note and asked for on a ' +
        'console instead; with nobody to ask (no console, or -NoGuide) the ' +
        'resume stops, or the row whose sign-in needs it fails, and the text ' +
        'names the vault parameter to give again. The name of a vault secret ' +
        'is recorded once the secret was read, and comes back only from a run ' +
        'folder restricted to the current user at the time of the resume (a ' +
        'live check of the folder: one on a share or reached as a link, or one ' +
        'another account has access to, is not): whoever can write a run ' +
        'folder could name another secret of the vault in its manifest. Else ' +
        'one note names the parameter to give again, and the resume asks as it ' +
        'would with no vault. ' +
        'A resume of an Export run given -Redact, -AdminUIINI or -NoIni ' +
        'with another value than its run is refused with nothing done, as the ' +
        'cycle switches named below are. -Apply, ' +
        '-Force and -NoGuide are given again: a ' +
        'resume on a console may answer the questions its run had nobody for, ' +
        'and each run is confirmed on its own. A resume continues the rows of ' +
        'its own run: since 0.11.6 a selected row the run never had (a row ' +
        'added to the workbook, a blank Environment cell read as Default) is ' +
        'left out with a note. A resume is refused, with nothing ' +
        'done, when it gives -InPlace, -RenameOld, -ManualCutover or ' +
        '-ImportAfterDeploy with the other value than its run, another workbook ' +
        '(the same content under another path is a note), another sheet ' +
        '(0.11.6; sheet names compare without regard to letter case), a row ' +
        'whose Fqdn differs from its state file, a row whose replacement the run ' +
        'launched under another VM name than its plan names now (0.11.6: a resume ' +
        'continues the replacement it deployed; the name goes back into the ' +
        'NewName column or name= of the INI), a Verify given another -InService ' +
        'or -ExpectRelease than its run (0.11.22), or -Only naming a row the run ' +
        'never had. The workbook of a resume is the one of its run, never the one ' +
        'of the settings file (0.11.22). A state file which is empty is an error, ' +
        'never read as a row not started.')
    Write-UiText ('A run folder others can write to (0.11.22). The manifest names the programs ' +
        'and the places a resume uses: -UagDeployScript, -OvfToolPath, -Browser ' +
        'given as a path, -BrowserProfileDir, -VCenter and -SkipCertificateCheck. ' +
        'They come back without a question only from a run folder restricted to ' +
        'the current user. From another one (on a share, reached as a link, open ' +
        'to other accounts) the script shows the values on a console and asks once ' +
        'whether to take them, the whole word yes; with nobody to ask they are not ' +
        'taken back and are given again on the command line. A warning says why: ' +
        'whoever can write a run folder decides what the resume deploys and where ' +
        'its credentials go (the prepared INI, the OVA, the INI folder). Keep the ' +
        'run folders on a local disk of the computer which runs the script.')
    Write-UiText ('With -RepairIdpMetadata (or yes at its one question) the run folder also ' +
        'holds each re-wrapped copy of IdP metadata: export/<Name>/<exported ' +
        'name>-rewrapped.xml, deploy/<Name>/<file name>-rewrapped.xml and ' +
        'import/<Name>/<host>-SAML-IdP-<entity>-<stamp>-rewrapped.xml (IMPORT and ' +
        'DEPLOY below).')
    Write-UiSection 'AUTHENTICATION'
    Write-UiText ('JWT (default, or AuthMode JWT in the workbook): the password goes to each ' +
        'appliance once, in POST /rest/v1/jwt/login; every other call carries the ' +
        'short-lived bearer token, invalidated when the appliance is done. Basic: the ' +
        'password on every request. SAML (AuthMode SAML): an appliance whose admin ' +
        'SAML is on has no password login, so the script opens a browser (-Browser, ' +
        'or the first found; -Browser lists the order per platform) on the ' +
        'appliance''s admin login, lets the administrator sign in at the identity ' +
        'provider, takes the session cookies and the XSRF token from the browser ' +
        'and closes the tab; every call then carries them. By default every ' +
        'sign-in opens a browser of its own on a new, empty profile and closes ' +
        'it, so every sign-in asks for the password and the second factor. With ' +
        '-SharedBrowserProfile the sign-ins of a run share one browser on a ' +
        'temporary profile made for the run (never a profile of this computer): ' +
        'the first sign-in takes the password and the second factor, the later ' +
        'ones open as tabs in the same window and ride the session at the ' +
        'identity provider; the window stays open during the run, and the ' +
        'script closes it and deletes the profile at the end. It is opt-in ' +
        'since 0.10.5, because the local port the browser is steered through ' +
        'then stays open for the whole run (the SECURITY page says what ' +
        'follows). -BrowserProfileDir does the same on a folder kept between ' +
        'runs. A tab open in this window before a sign-in is left alone. ' +
        'Firefox and Safari have a session of their own per sign-in. The ' +
        'console rings its bell when a window opens (-NoBell); a sign-in ' +
        'nobody finished within 5 minutes is asked for again on a console ' +
        '(the whole word yes opens it again). The question waits ' +
        '-SignInAnswerMinutes for its first key (10 by default, 0 for no ' +
        'limit); with no key in this time, and after a no, the row fails. A ' +
        'page of the identity provider left open has a time limit of its own, ' +
        'which no switch of this script changes. One browser login per IdpGroup ' +
        'before any work: the cookies of the first member are tried on the next ' +
        'member of the group and a refusal means one more login for it. A cycle ' +
        'opens the browser logins of a block at the start of the block, right ' +
        'before its exports, so the sessions are fresh when the block needs ' +
        'them: somebody is at the console at the start of every block with SAML ' +
        'rows, and the dry run says so. A login ' +
        'which fails (the appliance unreachable, the sign-in abandoned) fails its ' +
        'row only; the rest of the fleet goes on. A session ' +
        'the appliance drops mid-run (an admin-server restart) is opened again in ' +
        'this process only (-ThrottleLimit 1 for such fleets in Export and Verify; a ' +
        'cycle re-opens the browser in this process). The session cookies ' +
        'live in memory, masked in every log, never written. Every request refuses ' +
        'redirects, checks the Content-Type and the body structure before anything ' +
        'is saved.')
    Write-UiSection 'IMPORT'
    Write-UiText ('For each selected row the source file is the aggregate the export wrote ' +
        '(-FromRun: export/<Name>/<host>-settings-<stamp>.json, with its auth-method ' +
        'side files; -JsonFolder: <Name>.json under <folder>/<Environment>/, then ' +
        '<folder>/, then a recursive search which skips every backup folder). The ' +
        'file must be the settings aggregate and carry no [REDACTED] secret. Rows ' +
        'without a file are listed and left unchanged. With -Apply, per appliance:')
    Write-UiText '1. The full backup of Export under import/<Name>/backup/ (a failed backup, or one without a part this import overwrites, leaves the appliance unchanged).'
    Write-UiText '2. Identity match: uagName, ip0 and ip1 of the file (and ip2, when both hold one) must equal the appliance''s; another appliance is refused unless -AllowCrossAppliance (see IDENTITY MATCH AND DISASTER RECOVERY).'
    Write-UiText '3. Admin SAML guard: a file which turns admin SAML on, turns it off on an appliance which has it on, points it at another IdP or carries metadata of another signing key for the admin IdP is refused unless -AllowAdminSamlChange; with it, a second local admin session is opened after the PUT to prove the login, and the recovery (adminreset --adminSaml on the console) is printed when it fails. The same IdP (the same signing key) whose copy in the file carries a CA:TRUE signing certificate while the appliance holds a CA:FALSE copy is imported with the appliance''s own metadata kept (the repaired copy of UAG-14582), noted in the result. A change of spEntityId or signAuthNRequestWithAdminCert is a warning (0.11.22): the identity provider may refuse a login signed or named another way.'
    Write-UiText '   IdP metadata repair (UAG-14582): UAG 26.06 to 26.09.0 drop an IdP signing certificate marked CA:TRUE from the admin SAML provider, and the admin SAML login then fails while the local admin is off (26.09.1 takes it). When the body about to be sent turns admin SAML on with such a certificate for its admin IdP, and the appliance reports a release from 26.06 to 26.09.0 (a release not readable counts as one of them): (a) an import changing the admin SAML login (let through by -AllowAdminSamlChange) needs -RepairIdpMetadata, or the whole word yes at one question per run on a console, and is refused at this step without it; (b) an import into an appliance holding the same certificate goes on unchanged with a warning without it. With it the body carries a copy re-wrapped as CA:FALSE over the same public key, saved as import/<Name>/<host>-SAML-IdP-<entity>-<stamp>-rewrapped.xml; the file being imported is never written, and the read-back compares with the body sent. The dry run names the file''s certificate; with -TestConnection it names the case per appliance. Inside a cycle nothing is asked: a row is refused right after its export, before any shutdown, when its import would need the switch.'
    Write-UiText '4. The auth-method objects of the export (certificate-auth, securid-auth, radius-auth) are PUT first and read back; a method the target lacks is created.'
    Write-UiText '5. PUT /rest/v1/config/settings with the file; the response is kept and hasErrorHappened and systemSettings.warnMessages reported (UAGW00384 is expected: the OVF network block cannot be changed by an import).'
    Write-UiText '   A Kerberos realm the appliance already holds is left out of the body (the PUT refuses a duplicate realm, UAGE00052, and flags the whole response); held with other settings it is a warning and a read-back difference, changed in the Admin UI.'
    Write-UiText '6. The settle poll on /rest/v1/monitor/stats: at least as many edge services as the file enables, every one RUNNING, -SettleStableCount polls in a row.'
    Write-UiText '7. GET the configuration again and compare it with the file; differences land in <Name>.diff.txt. A setting the appliance held before the import and the file lacks is reported as kept from before the import, and counts as a difference (0.11.22; in a cycle, into a new appliance, a note).'
    Write-UiText '8. The ssh* keys of the file through GET, overlay, PUT and GET of /rest/v1/config/system (the aggregate PUT cannot carry them).'
    Write-UiText ('-NoSideObjects skips steps 4 and 8 (the aggregate only). The run stops at the ' +
        'first failed appliance unless -ContinueOnError; -Resume picks up after it. ' +
        'An import stopped while its PUT was under way is reported as in progress, ' +
        'with its backup named (0.11.22): read the appliance before anything else. ' +
        'A rollback is -Mode Import -FromRun <the import run> -Only <Name> -Apply: ' +
        'the pre-change backup is found under import/<Name>/backup/.')
    Write-UiSection 'IDENTITY MATCH AND DISASTER RECOVERY'
    Write-UiText ('By default the import proceeds only when uagName, ip0 and ip1 in the file ' +
        '(and ip2, when both hold one) equal the values the appliance reports: a rollback goes back into the ' +
        'appliance the file came from. -AllowCrossAppliance lets a file go into another ' +
        'appliance (disaster recovery into a rebuilt one). The run then prints, before ' +
        'the PUT, what the body carries from the source: the addresses and the ' +
        'deploymentOption (kept by the appliance, UAGW00384), the uagName and the ' +
        'allowedHostHeaderValues, every masked secret (*****: UEM console passwords, ' +
        'RADIUS shared secrets, PFX passwords, keytabs; kept on the same appliance, ' +
        'EMPTY on a rebuilt one and to be entered again), the admin SAML settings and ' +
        'the IdP metadata (UAG-14582: a CA:TRUE signing certificate carries the lockout ' +
        'to the target), sshPasswordAccessEnabled. When neither the file nor the ' +
        'appliance has a uagName, an ip0 or an ip1 to compare, the import is refused ' +
        'too, unless the switch is given (0.11.22). The import of a cycle into its new ' +
        'appliance has run on a live system; an import with -AllowCrossAppliance is ' +
        'not yet proven in the lab (NOT-YET-PROVEN.md): use it on a sacrificial ' +
        'appliance first, with its console at hand.')
    Write-UiSection 'WHAT THE IMPORT DOES NOT CARRY'
    Write-UiText ('The interface certificates and their private keys, PFX material, keytabs, ' +
        'admin users and the write-only syslog fields: the appliance never returns ' +
        'them. Secrets come back masked as *****: on the same appliance the stored ' +
        'value is kept, on a rebuilt appliance it is empty. The ssh keys and the ' +
        'auth-method objects ARE carried, as side objects read back separately.')
    Write-UiSection 'DEPLOY'
    Write-UiText ('Each selected row has a deployment INI: a kept file (IniFile, relative to -IniFolder or ' +
        'the workbook''s folder) or, with a blank IniFile, an export (DEPLOYING ' +
        'FROM AN EXPORT below); the INI''s name= is the VM name, unless the ' +
        'NewName column of the row names another (the name is then written into ' +
        'the prepared copy, never into the INI). Several rows may name one INI ' +
        'since 0.10.8, each with its own NewName and override columns; two rows ' +
        'left on one VM name or one address stop the dry run. The vSphere keys an INI lacks are ' +
        'filled first, into a prepared copy (PLACEMENT AND THE PREPARED INI below). ' +
        'The dry run stops before any work on: ' +
        'quoted values (UAG-14474), the combined [Airwatch] SEG and Content Gateway ' +
        'flags, a value other than true or false in one of the five keys of ' +
        '[General] the package checks (sshEnabled, sshPasswordAccessEnabled, ' +
        'sshKeyAccessEnabled, tlsPortSharingEnabled, dsComplianceOS), a key before any ' +
        'header, ''key = value'' lines the module drops, a PASSWORD placeholder or a ' +
        'password inside target=, deploymentOption inconsistent with the NIC keys, ' +
        'an ipModeN the module does not know and an IPv6 address with no ' +
        'v6ipprefixN (0.11.22), ' +
        'missing file pointers (relative to the package folder, where the child ' +
        'runs), an OVA older than -PackageRelease, cgConfigurationId in a Content ' +
        'Gateway section or memConfigId in a SEG section (the module reads cgConfigId ' +
        'and memConfigurationId only), a VM name or address used twice, ' +
        'a VM of the same name in the VM folder the new VM goes to (-AllowOverwrite; ' +
        'since 0.11.7 a VM of the name in another folder is left alone and named in a ' +
        'note, read from the stock script and the OVF Tool options and not yet proven ' +
        'in the lab; a vCenter 6.5 to 6.7 or any doubt about the folder judges the name ' +
        'in the whole vCenter, as before), a VM folder the INI or a ' +
        'workbook column names which the datacenter of the target does not hold ' +
        '(since 0.11.6), an address answering ' +
        '(-AllowAddressInUse). A quiesceMode other than true or false is a ' +
        'warning (0.11.22): the appliance would boot in service. It then prints ' +
        'the plan, the prompts the child will ' +
        'still raise, and whether the children run one after the other or in windows.')
    Write-UiText ('With -Apply, after the confirmation phrase, per appliance: the launch copy ' +
        'of the INI with the vCenter password inside target= (deleted after the ' +
        'child), the child in the package folder under deploy/<Name>/<vm>.transcript.txt ' +
        'with -ceipEnabled false named and -noSSLVerify unless ' +
        '-VerifyVCenterCertificate (VCENTER below), the verdict (exit 0 AND the line "UAG virtual ' +
        'appliance <name> deployed successfully"; the module exits 0 on its own ' +
        'validation errors), the ovftool log copied and scrubbed, <name>.cfg deleted ' +
        '(WHAT REACHES OVF TOOL below). Then the state is deployed, and ' +
        'the verification decides whether the appliance IS deployed: the admin API ' +
        'of the INI''s management address (ip1 on two or three NICs, ip0 on one) up ' +
        'to -BootTimeoutMinutes with the admin password of the deploy, then the ' +
        'seven checks (VERIFICATION below) with the evidence under verify/<Name>/. ' +
        'When the INI turns admin SAML on, the local admin is off from the first ' +
        'boot: the wait probes without a login (a redirect to the SAML login means ' +
        'up), then one browser login opens on the new appliance and serves every ' +
        'later step of its row; the identity provider must know the new appliance''s ' +
        'admin host as a service provider.')
    Write-UiText ('IdP metadata repair (UAG-14582): UAG 26.06 to 26.09.0 drop an IdP signing ' +
        'certificate marked CA:TRUE from the admin SAML provider, so an appliance ' +
        'deployed with admin SAML on and such metadata comes up with the local ' +
        'admin off and no working SAML login. When an INI turns admin SAML on ' +
        '([adminSAMLSettings] enable=true with an entityId), the metadataXmlFile ' +
        'of its admin IdP (the [IDPExternalMetadataN] section whose entityID equals ' +
        'it, else whose file carries it) holds such a certificate, and the OVA is ' +
        '26.06 to 26.09.0 (a release not readable from its name counts as one of ' +
        'them; an OVA of 26.09.1 or later takes the certificate and gets one ' +
        'warning while a fresh deployment of it is not yet proven in the lab), ' +
        'the dry run stops on the row unless -RepairIdpMetadata is given, or the ' +
        'whole word yes is typed at one question per run on a console. With it ' +
        'the prepared INI points metadataXmlFile at a copy re-wrapped as CA:FALSE ' +
        'over the same public key, deploy/<Name>/<file name>-rewrapped.xml in the ' +
        'run folder: computed in the dry run, written with -Apply only. The INI ' +
        'and the metadata file are never written; the plan lists the fill, and ' +
        '-Resume uses the same copy. An INI holding a credential-like value is ' +
        'not copied for it either (PLACEMENT AND THE PREPARED INI below). The ' +
        'copy is an interim measure for UAG 26.06 to 26.09.0: 26.09.1 and later ' +
        'take the original metadata. Until the upgrade the copy is built again ' +
        'whenever the identity provider rotates its signing key. In Export the same switch writes a ' +
        're-wrapped copy next to each exported IdP metadata XML holding such a ' +
        'certificate (<name>-rewrapped.xml); the export itself is never refused.')
    Write-UiText ('A failed appliance never stops the next one. -Resume <run> -Apply skips an ' +
        'appliance already verified and verifies again one already deployed; the ' +
        'vCenter lookup and the address probe leave those out. The plan of a ' +
        'resume opens with one line per row (So far, Continues at), and its ' +
        'confirmation counts the virtual machines left to create and the ' +
        'deployed appliances verified again.')
    Write-UiText ('Into service (0.11.2). An INI with quiesceMode=true boots its appliance ' +
        'quiesced: verified, it still answers 503 on its health URL and takes no ' +
        'traffic. -IntoService finishes the job for each row: after its seven ' +
        'checks the appliance is un-quiesced, its health URL has to answer 200 ' +
        'within -CutoverWaitSeconds, and the seven checks run once more with the ' +
        'appliance expected in service. -StayQuiesced leaves the appliances ' +
        'quiesced; one whose INI sets no quiesceMode=true is in service from its ' +
        'first boot, with the switch or without it. With neither switch an apply ' +
        'on a console asks once, before ' +
        'the confirmation phrase; a dry run, a run with no console and -NoGuide ' +
        'ask nothing and leave them quiesced. The decision is kept with the run: ' +
        '-Resume takes it back, so a run stopped at a missed sign-in is finished ' +
        'by the resume command the console prints. A run which ended verified ' +
        'and quiesced prints the command which puts its appliances into service: ' +
        'its own -Resume with -IntoService.')
    Write-UiSection 'DEPLOYING FROM AN EXPORT'
    Write-UiText ('Since 0.11.0 a row needs no hand-made INI. The INI of a Deploy or Cycle ' +
        'row is, in this order: the kept INI its IniFile names; else the ' +
        'deployment INI of the export of the row its CloneFrom names; else the ' +
        'one of the export of the row itself. So an upgrade leaves IniFile blank ' +
        '(the settings come from the running appliance), and a new appliance ' +
        'made like a sibling names the sibling in CloneFrom and gets its own ' +
        'addresses and names from override columns (WORKBOOK COLUMNS below).')
    Write-UiText ('The export is read from the baseline: the export of each appliance the ' +
        'administrator last saved as right, one folder per row under ' +
        '-BaselineFolder (default: a folder named baseline next to the ' +
        'workbook, so on a share every machine reads the same one). -Mode Export ' +
        '-SaveBaseline writes it: the export of each row exported becomes its ' +
        'baseline, and the one before is kept once as <Name>.previous. Nothing ' +
        'else writes a baseline. A row with no baseline yet takes the newest ' +
        'export of the row in a run folder under -OutputRoot, with a note. A run ' +
        'folder is passed over, with a note naming it, when its export was made ' +
        'with -Redact or -AdminUIINI or did not complete, or when its records ' +
        'cannot tell; with none left the dry run stops and names the command. ' +
        'The dry run signs in to no appliance for this: it reads files.')
    Write-UiText ('What an export cannot give is said in the plan. The two interface ' +
        'certificates: an export never holds a private key, so without the ' +
        'override columns [SSLCert] pfxCerts and [SSLCertAdmin] pfxCerts (or ' +
        'pemCerts and pemPrivKey) the new appliance generates its own. The ' +
        'settings the INI of an export does not carry (authentication methods, ' +
        'JWT, outbound proxy, endpoint compliance, Workspace ONE Intelligence, ' +
        'OIDC, keytabs): a cycle brings them with -ImportAfterDeploy. The OVA: ' +
        '-OvaPath. The placement: read from the VM being replaced, as for every ' +
        'INI lacking it. The side files of the export (certificates, identity ' +
        'provider metadata, SSH public keys) are read from the baseline folder ' +
        'itself, on whatever machine it is opened. When a part of the export of an ' +
        'appliance could not be read, -SaveBaseline keeps the baseline it had and ' +
        'names the part (0.11.22). Not yet proven in the lab: no appliance has ' +
        'been deployed from the INI of an export (NOT-YET-PROVEN.md); the ' +
        'first one belongs on a sacrificial appliance.')
    Write-UiText ('A cycle deploys what its dry run showed: the INI of the baseline. Its ' +
        'own export of the old appliance, made as its first step, stays the ' +
        'record, the rollback and the source of the import; the list printed ' +
        'after it names every setting in which the appliance moved away from ' +
        'its baseline.')
    Write-UiSection 'PLACEMENT AND THE PREPARED INI'
    Write-UiText ('A deployment INI says where the new VM goes: [General] target (the vCenter, ' +
        'the datacenter and the cluster or host), ds (the datastore), the networks ' +
        'of its deploymentOption (netInternet, netManagementNetwork, ' +
        'netBackendNetwork) and source (the OVA). Since 0.10.0 Deploy and Cycle fill ' +
        'the keys an INI lacks; a key the INI holds is never changed, with five ' +
        'named exceptions, each shown in the plan: -OvaPath for source, ' +
        '-IntelligenceCredentials for a pointer to a missing file, ' +
        '-RepairIdpMetadata for the metadata of the admin identity provider, ' +
        'since 0.10.7 the NewName column for name and, since 0.10.8, an override ' +
        'column of the workbook for its key (WORKBOOK COLUMNS below).')
    Write-UiText ('The NewName column names the VM of the new appliance. Left blank, the ' +
        'VM takes the name= of its INI. Filled with another name, the prepared ' +
        'INI carries this name and the plan says so (name: the NewName column of ' +
        'the workbook, in place of the INI''s own name ...). One INI therefore no ' +
        'longer has to be copied for a name alone. The name follows the rules of a ' +
        'name in an INI: 32 characters at most, no quote, backtick or $.')
    Write-UiText ('The values come from the appliance being replaced: its VM (the VmName ' +
        'column, else Name) is read through the vCenter API: the datastore of its ' +
        'first disk, the port groups of its first three NICs (Internet, Management, ' +
        'Backend), its datacenter, its cluster and, when DRS is off on the cluster, ' +
        'its ESXi host. DRS (Distributed Resource Scheduler) is the vSphere cluster ' +
        'feature which chooses the ESXi host for a VM; with DRS off nobody chooses, ' +
        'so OVF Tool has to be told the host. The vCenter is the one in the INI''s target; an INI without ' +
        'a target needs -VCenter, or the answer to one question. On a console the ' +
        'placement is shown and one question asks whether the new appliance goes to ' +
        'the same placement; a no, or no VM to copy from, opens numbered lists ' +
        '(datacenter, cluster, the host when DRS is off, the VM folder, datastore, ' +
        'one port group per network), and the answers are offered again for the ' +
        'following rows. ' +
        'With no console the placement found is used and the plan names every ' +
        'value; a target or ds not found stays an error. A network key not found ' +
        'is a warning side by side (uagdeploy.ps1 hands OVF Tool only the ' +
        'networks an INI names) and, since 0.10.1, an error in place, where the ' +
        'old appliance would be down first.')
    Write-UiText ('The VM folder (0.11.3). A VM sits in a VM folder of its datacenter, or ' +
        'at its top level, and OVF Tool creates the new VM at the top level unless ' +
        'the INI names a folder ([General] folder, a path under the datacenter such ' +
        'as Prod/UAG). When the target is filled from a placement and the INI ' +
        'names no folder, the VM folder of the appliance being replaced is read ' +
        'too and written into the prepared INI, so the new VM lands next to the ' +
        'old one. The placement shown on a console has a line for it, and the ' +
        'numbered lists offer the VM folders of the datacenter by their path (0 ' +
        'is the top level). A folder the INI names, or a workbook column headed ' +
        '[General] folder, is never changed; an INI which names its own target ' +
        'keeps its own folder. A folder which cannot be read stops nothing: one ' +
        'note says so and the new VM goes to the top level, as before 0.11.3.')
    Write-UiText ('The built target reads vi://<user>@<vcenter>/<datacenter>/host/<cluster>, ' +
        'never with a password. A datacenter inside a vCenter folder needs ' +
        '-DatacenterFolder: the API does not tell the folder, so it is asked once ' +
        'per datacenter on a console and taken as the top level otherwise (the plan ' +
        'says so). -NoPlacementDiscovery turns the placement off: no target, ds, ' +
        'VM folder or network key is read from vCenter, a missing target or ds ' +
        'is an error, as before 0.10.0, and a missing network key is ' +
        'left to the INI as it is side by side and is an error in place (the old ' +
        'appliance would be down before OVF Tool met the gap). The source is no ' +
        'part of the placement: -OvaPath still sets it, and a row without one is ' +
        'asked for the OVA on a console; with no console, or with -NoGuide, a ' +
        'missing source is an error. -NoVCenterCheck ' +
        'makes no vCenter call, so nothing is discovered.')
    Write-UiText ('-OvaPath sets source for every selected row, a file or an http(s) URL OVF ' +
        'Tool reads itself; the plan names each row whose own source it replaces. A ' +
        'row with no source and no -OvaPath is asked for once on a console. A URL ' +
        'with a user name or a password before its host is refused. Such a URL in ' +
        'an INI''s own source is the administrator''s: the dry run warns, and every ' +
        'line and file of the run shows it as https://***@host/....')
    Write-UiText ('The INI of the administrator is never written. The fills are line edits of ' +
        'a copy, the prepared INI: in memory during a dry run (nothing is written ' +
        'under the output folder), and deploy/<Name>/<vm>.prepared.ini in the run ' +
        'folder with -Apply. The checks of the dry run, the child and check 7 read ' +
        'the prepared INI; the plan lists every fill with its origin. -Resume reads ' +
        'the prepared INI of the run folder again: the same placement, no question.')
    Write-UiText ('The prepared INI holds no secret. An INI with a password inside target, ' +
        'with a value under a key ending in password, secret, passphrase or pwd ' +
        '(or under accessKey or communityName), or with a source URL carrying a ' +
        'user name or a password, is deployed as it is or not at all: when a fill, -OvaPath or an ' +
        'Intelligence section left out would change such an INI, the dry run stops ' +
        'and names the keys (never the values). Take the value out of the INI (the ' +
        'module asks for it in the child), or write the missing keys into the INI ' +
        'by hand. For the same reason an INI which is not UTF-8 text (saved in a ' +
        'legacy code page) is not copied: save it as UTF-8 first.')
    Write-UiText ('Two cases are no reason to stop, since 0.10.7. A value of asterisks ' +
        '(apiServerPassword=*****) is the mask an Admin UI export writes in place ' +
        'of a stored secret, not a secret: it draws no warning and is copied as it ' +
        'is. A real value in a line the deployment package never reads from an INI ' +
        '(apiServerPassword, outboundProxyPassword, sharedSecret, sharedSecret_2: ' +
        'the package asks for these, or takes a parameter) is left empty in the ' +
        'prepared INI and the plan names the line; the deployment is the same, ' +
        'and the copy holds no secret. The dry run still warns about the value in ' +
        'the INI itself. The two keys the package does read from an INI (accessKey ' +
        'of [SecurIDAuth], clientSecret of ' +
        '[OpswatEndpointComplianceCheckSettings]) keep the rule above; asterisks ' +
        'in one of them draw a warning, since the package would hand the ' +
        'asterisks to the appliance as the value.')
    Write-UiText ('Workspace ONE Intelligence: an INI whose sections name Intelligence ' +
        'settings needs the credentials file of each settings name (the file ' +
        'downloaded from the Intelligence console; encodedCredentialsFile points at ' +
        'it). When a file is missing: -IntelligenceCredentials @{ ''<name>'' = ' +
        '''<file>'' } fills the pointer; -NoIntelligence leaves the Intelligence ' +
        'sections out of the prepared INI with one warning per section (configure ' +
        'it in the Admin UI after the deployment); on a console the script asks; ' +
        'with no console the dry run stops with an error naming both parameters. ' +
        'Only the path travels: the file is never read here. The manifest keeps ' +
        'each name with its path, so -Resume uses the same files without the ' +
        'parameter; a file moved since is an error naming the manifest. When a ' +
        'section left ' +
        'out defines the compliance check provider an edge service names ([Horizon] ' +
        'endpointComplianceCheckProvider), the dry run stops: what an appliance ' +
        'does with a provider it does not hold is not known, so the key goes out ' +
        'of the INI as well, or the credentials file is named.')
    Write-UiSection 'CYCLE'
    Write-UiText ('The row is the appliance being replaced: Fqdn and AuthMode are its, IniFile ' +
        'is its replacement''s deployment INI (another VM name and other addresses: ' +
        'both appliances stay up for the cut-over, so an INI reusing an address of ' +
        'the old appliance, on whatever interface, is refused after the export). The dry run runs every ' +
        'Deploy check and prints the plan. With -Apply, after the phrase, block by ' +
        'block (BLOCKS AND ORDER below), per row:')
    Write-UiText '1. Export of the old appliance (the full layout of Export under export/<Name>/) and its release from /rest/v1/monitor/stats; the record and the rollback.'
    Write-UiText '2. Deploy of the new appliance and the seven checks, as in Deploy; quiesceMode=true in the INI boots it quiesced, out of the pool.'
    Write-UiText '3. With -ImportAfterDeploy, the export into the new appliance as Import does (backup, PUT, settle, read-back, side objects), cross-appliance by design: uagName becomes the new name, quiesceMode stays as the INI intends until the cut-over. A file turning admin SAML on, or off on an appliance which has it on, needs -AllowAdminSamlChange; after turning it on the admin session for the next steps is then a browser login on the new appliance. The import makes the old appliance the master of the settings: a setting of the INI outside the network block is set back to the old value. Since 0.10.7 each row lists, right after its export and before anything is shut down, the settings its INI sets differently (import/<Name>/overwrite-preview.json holds every key); nothing is refused on the list.'
    Write-UiText '4. The second verification under verify/<Name>/second/: the services of the live configuration RUNNING, the OVA release, quiesceMode as intended, the health URL, the VM in vCenter. Check 7 is left out on purpose and its line says why: after an import the live configuration is the export''s, and the read-back of the import is its comparison.'
    Write-UiText '5. The cut-over (CUT-OVER below) unless -ManualCutover; then the state is done. -RetireOld prints the checklist for the old appliance.'
    Write-UiText ('A failure leaves the old appliance in service and the row failed at its step; ' +
        '-Resume <run> -Apply continues every unfinished row at its first step not done ' +
        '(the export is kept, a deployed VM is verified again, an accepted import is ' +
        'not sent again, both quiesce states are read again before the cut-over). ' +
        'The plan of a resume opens with one line per row (So far, Continues at), ' +
        'read from the state files; in place a column says what is true now for ' +
        'each row (the old VM on, off or powered on again; the replacement ' +
        'deploying, deployed or none); a block whose rows are all done reads ' +
        'done. Its confirmation says it continues the run, names the start of ' +
        'the run and counts what is left, with the names: the virtual machines ' +
        'to create, the appliances to shut down, the imports and the rows to put ' +
        'into service or to cut over; a count of zero has no line. The phrase ' +
        'counts every selected row of the run, as the phrase of the run did.')
    Write-UiText ('The local admin credential of the old appliances is asked for only when ' +
        'a selected row with AuthMode JWT or Basic still has a step on its old ' +
        'appliance: its export, the quiesce of the cut-over, the quiesce of ' +
        '-DrainSeconds before the shutdown, or the un-quiesce of an appliance ' +
        'this run quiesced. A cycle whose rows are all SAML asks for none; ' +
        '-Credential or -SecretName is taken as given. The passwords of the new ' +
        'appliances are asked for as in Deploy; the two differ by design.')
    Write-UiSection 'CUT-OVER'
    Write-UiText ('The load balancer''s health check decides who serves: GET /favicon.ico (or the ' +
        'healthCheckUrl) answers 200 on an active appliance and 503 on a quiesced ' +
        'one, so the load balancer needs no change. Order: the new ' +
        'appliance''s quiesceMode is set to false through PUT /rest/v1/config/system ' +
        'and the stats must show the flag and the overall status RUNNING (the status ' +
        'lags the flag, up to five minutes on 2609; at the end of the window the flag ' +
        'is the result and the status advisory), then its health URL must answer 200 ' +
        'within -CutoverWaitSeconds; only then the ' +
        'old appliance''s quiesceMode is set to true and its health URL must answer ' +
        '503. A failure between the two leaves the old appliance active and says ' +
        'so; a failure at the old appliance, once the new one answers 200, says ' +
        'the new appliance is in service and what became of the old one. When ' +
        'the sign-in to the old appliance fails there, both appliances serve, the ' +
        'row fails at its cut-over (0.11.22; it read done before), and a -Resume ' +
        'signs in again and finishes it. In a ' +
        'cycle each appliance is judged on its own address: the healthCheckUrl ' +
        'it holds gives the path on its ip0 (the new appliance read live, the ' +
        'old one from its export of the run), and of a setting which is a full ' +
        'URL only the path and query are probed there, with one note; should ' +
        'both URLs still be one, the cut-over stops before anything is changed. ' +
        'Both quiesce states are read first, so a resumed run changes only what ' +
        'is not yet in place. Evidence: verify/<Name>/cutover.txt and the quiesce ' +
        'record in state/<Name>.json. -ManualCutover leaves both states alone for an ' +
        'operator who moves the pool by hand. Not yet proven in the lab: a cycle ' +
        'side by side, the default of this mode, and its cut-over ' +
        '(NOT-YET-PROVEN.md); the cycle in place has run on live systems. Run ' +
        'the first one on a sacrificial pair.')
    Write-UiSection 'IN PLACE'
    Write-UiText ('-InPlace replaces an appliance on its own addresses under a new VM name, for ' +
        'a fleet whose pool and DNS must not change: after the export the appliance ' +
        'being replaced is shut down through the vCenter API (a guest shutdown through ' +
        'VMware Tools; a hard power-off only after a question, below), its addresses are probed ' +
        'free (unless -NoAddressProbe), the replacement is deployed on them and ' +
        'verified, imported into with ' +
        '-ImportAfterDeploy and verified again, then un-quiesced and required to answer ' +
        '200 (into service). The new appliance is reached at the row''s Fqdn, the name ' +
        'the identity provider and the certificate know, since the shutdown freed it; an ' +
        'admin SAML login on it matches the registration the old appliance had. The old ' +
        'VM stays powered off as the rollback (power the new VM off, then the old one ' +
        'on); this is the one case in which the script powers a VM off, and it never ' +
        'deletes one. The VmName column names the old VM in ' +
        'vCenter (blank: the row''s Name); the INI name must differ from it unless ' +
        'the old VM sits outside the VM folder the replacement goes to (0.11.7), ' +
        '-RenameOld or -AllowOverwrite. ' +
        '-DrainSeconds quiesces the old appliance, waits for its 503 and this long before ' +
        'the shutdown. A deploy which fails before the replacement is powered on powers ' +
        'the old VM on again and says so; -Resume shuts it down again. An old appliance ' +
        'the drain quiesced boots quiesced; since 0.10.1 the restore waits for its admin ' +
        'API and sets quiesceMode back to false, and the row reads action needed when ' +
        'it cannot. A network key of the INI not discovered stops an in-place row in the ' +
        'dry run (the old appliance would be down first). The rows of a ' +
        'block (the rows sharing one Pair value) are down together for OVF Tool and ' +
        'the first boot when their children run in separate windows (Windows, ' +
        '-ThrottleLimit given above 1); in this console they go down one at a time. An ' +
        'appliance is shut down only when a window slot or the console is free for ' +
        'its replacement, never earlier, so no appliance waits powered off. Put the ' +
        'two members of one load-balanced pair in two different blocks, so one of ' +
        'them always serves. A replacement under the old VM name in the VM folder of ' +
        'the old VM needs -AllowOverwrite (OVF Tool deletes the old VM) or -RenameOld ' +
        '(the old VM is kept under another name); the script tells the old VM from ' +
        'the new one by its vCenter id, not by its name. Since 0.11.7 neither is ' +
        'needed when the old VM sits in another VM folder than the one the ' +
        'replacement goes to (the top level of the datacenter for an INI naming no ' +
        'folder): OVF Tool replaces a VM of the name in its own folder ' +
        'only (read from the stock script and the OVF Tool options, not yet proven ' +
        'in the lab), so the old VM stays powered off as the rollback under its own ' +
        'name. Two VMs carry the name afterwards, and the next cycle of the row stops ' +
        'at them until the old one is deleted or renamed after the soak period.')
    Write-UiText ('The hard power-off question (0.10.0). A hard power-off cuts the power of a ' +
        'VM without its guest closing anything, so the script no longer does it on ' +
        'its own. When the guest shutdown is refused, or the VM is still on after ' +
        '-ShutdownWaitSeconds, the script asks in this console: ''<vm>'' is still ' +
        'powered on after <n> s. Force a hard power-off? (yes/no). Only the whole ' +
        'word yes powers the VM off; in a block run the question holds the block ' +
        'until it is answered. A no, and a run with no console or with -NoGuide, ' +
        'decline it: the row fails at its shutdown (declined), nothing is deployed ' +
        'for it, and a rename already done is taken back. Two cases follow. After ' +
        'a REFUSED guest shutdown nothing was started, so the old appliance keeps ' +
        'serving. After an ACCEPTED one the guest may still power the VM off a ' +
        'little later: with nobody to ask, the script reads the power state for 30 ' +
        's more, never calls the VM serving, and the row reads action needed; ' +
        'check the VM in vCenter and power it on when it went off. -ForcePowerOff ' +
        'restores the automatic hard stop of 0.8 and 0.9; a run folder started by ' +
        'an earlier version keeps it on -Resume.')
    Write-UiText ('-RenameOld (0.10.0). After its export each old VM is renamed to <its ' +
        'name><suffix> (-OldVmSuffix, default -old) through the vSphere Web Services ' +
        'API, then shut down, so the INI may give the new VM the name of the old ' +
        'one: the new VM takes the name and the old VM stays powered off under the ' +
        'suffixed name as the rollback. A rename which fails stops its row before ' +
        'any downtime. The rollback with a rename: power the new VM off, rename it ' +
        'or delete it, rename the old VM back, power it on. After a failed deploy ' +
        'the script powers the old VM on again and renames it back when its name is ' +
        'free; when a half-made VM holds the name, the old VM serves under the ' +
        'suffixed name and the row reads action needed with both names. The vCenter ' +
        'account needs the privilege Virtual machine > Edit inventory > Rename. ' +
        '-RenameOld and -AllowOverwrite exclude each other. Not yet proven in the ' +
        'lab (NOT-YET-PROVEN.md).')
    Write-UiText ('The guard before a launch (0.10.0, with or without -RenameOld). uagdeploy.ps1 ' +
        'starts OVF Tool with --powerOffTarget --overwrite, so a VM holding the ' +
        'INI''s name would be deleted. Right before each child starts, the name is ' +
        'looked up once more: a VM under it which the plan did not name stops the ' +
        'row, nothing is launched, and the old VM is powered on again. Since 0.11.7 ' +
        'the guard judges the name in the VM folder the new VM goes to, resolved ' +
        'again right before the launch: the path leading to another folder now ' +
        'makes the whole vCenter decide, and a folder gone stops the launch. It also ' +
        'runs before the launch of a Deploy row or a side-by-side row whose name a ' +
        'VM in another folder holds too. After each child the VMs of the name kept ' +
        'outside the folder are read by their ids; one gone, changed or not readable ' +
        'stops every later launch and shutdown of the run, the exit code is 1, and a ' +
        'resume of the run judges every name on the whole vCenter.')
    Write-UiSection 'BLOCKS AND ORDER'
    Write-UiText ('A block is the set of rows sharing one Pair value; a row without a Pair is ' +
        'a block of its own. Blocks run one after the other: the block whose rows ' +
        'carry the smallest Order goes first (ties by sheet line); inside a block the ' +
        'rows follow their own Order, blank last. The rows of a block are replaced ' +
        'together: every export first, then each old appliance is shut down (in ' +
        'place; renamed first with -RenameOld) and its uagdeploy child started as ' +
        'soon as a slot is free, up to ' +
        '-ThrottleLimit children at a time in separate windows on Windows, one at a ' +
        'time in this console otherwise. The chain after each child (verification, ' +
        'import, second verification, into service or cut-over) runs one row at a ' +
        'time in this console, in the row order of the block (-TailOrder Seq) or in ' +
        'the order the children finish (-TailOrder Finish). A failed row leaves the ' +
        'rest of its block running. The next block starts only when every row of the ' +
        'block is done; a row stopped for review or needing action stops the run; a ' +
        'failed row stops it unless -ContinueOnError; -Resume picks the run up at the ' +
        'first step not done. Rows sharing a Pair go down together in an in-place ' +
        'run: never give the two members of one load-balanced pair the same Pair ' +
        'value. The dry run warns when one block holds every selected row.')
    Write-UiSection 'VERIFICATION'
    Write-UiText ('"Deployed" is proven, never assumed from ovftool''s exit (the guide, section 8). ' +
        'The seven checks: 1. the VM exists in vCenter and is powered on (vSphere ' +
        'Automation API; needs -VCenterCredential or -VCenterCredentialByHost, ' +
        'skipped with -NoVCenterCheck); since 0.11.7 it is told apart by its id ' +
        'from a VM of the same name elsewhere: the VMs listed under the name right ' +
        'before the launch and the old VM are left out, the VM folder of the INI ' +
        'breaks a tie, and every later step of the row reads it by the id the first ' +
        'check recorded; two VMs it cannot tell apart fail the check, both named; ' +
        '2. /rest/v1/monitor/stats answers through the guard; 3. uagVersion equals ' +
        'the OVA release named in the INI, its patch level included (26.09.1 is not ' +
        '26.09.0), or -ExpectRelease, which replaces it for every row; 4. every ' +
        'edge service ' +
        'the INI defines reports RUNNING within -ServiceWaitMinutes (the stats lag the ' +
        'services by a minute or more after a first boot), then twice -VerifyPollSeconds ' +
        'apart; 5. quiesceMode ' +
        'reads as the INI intends; 6. the health URL (https://<ip0>/favicon.ico or ' +
        'healthCheckUrl) answers 200, or 503 while quiesced; 7. the applied ' +
        'configuration reads back equal to the INI''s intent for the keys the module ' +
        'writes (the addresses and deploymentOption, the edge services and their main ' +
        'URLs, admin SAML, CEIP off, the ssh keys through /v1/config/system, syslog), ' +
        'key by key from the module''s own mapping; OVF properties and file pointers ' +
        'are listed, keys without a confirmed mapping are reported, never guessed ' +
        '(verify/<Name>/config-check.json). A check without an intent is reported, ' +
        'never failed.')
    Write-UiText ('Deploy and Cycle verify against the INI the child read, the prepared INI ' +
        'included. A later -Mode Verify reads the INI the workbook names, never a ' +
        'prepared INI of a run folder (the VM name of check 1 is the NewName of the ' +
        'row when the column is filled): for a row whose source came from -OvaPath ' +
        'pass -ExpectRelease (check 3 has no release to compare otherwise), and for ' +
        'a row whose target the script filled check 1 is not run (the INI names no ' +
        'vCenter).')
    Write-UiText ('quiesceMode of an INI says how an appliance boots, not how it is meant ' +
        'to stay. For a fleet in service whose INIs say quiesceMode=true, -Mode ' +
        'Verify with -InService expects every appliance un-quiesced: check 5 ' +
        'expects false, check 6 then 200, and check 7 leaves the one key out. ' +
        'Without the switch check 5 fails for such an appliance.')
    Write-UiSection 'PASSWORDS AND PROMPTS'
    Write-UiText ('One prompt per credential, before any child starts: the root and admin ' +
        'passwords (or -RootPassword/-AdminPassword as SecureStrings, or ' +
        '-RootSecretName/-AdminSecretName from SecretManagement), checked against the ' +
        'strictest policy among the selected INIs (the module''s rules: root 6+ ' +
        'characters and the passwordPolicy* keys, admin 8+ with a digit, upper, ' +
        'lower and one of !@#$%^&*(); no quote, backslash, backtick or whitespace, ' +
        'which the module''s -rootPwd path does not escape). A FIPS appliance needs ' +
        'an admin password of 14 characters or more, which the script checks only ' +
        'when the INI says [General] adminPasswordPolicyMinLen=14; the UEM console password ' +
        'once per [Airwatch*] section kind (-UemPassword @{ AirwatchTunnelGateway = ' +
        '<SecureString> }), handed through the module''s -aw*Pwd parameters so the ' +
        'child never asks (a wrong UEM password is a failed login on the tenant''s ' +
        'service account: check it first); the vCenter credential (-VCenterCredential) ' +
        'for the placement discovery, the lookup, the rename, the launch copy and ' +
        'check 1, asked for once, before the dry run''s checks when an INI lacks a ' +
        'vSphere key; a run naming two or more vCenter servers is asked per server, ' +
        'or given -VCenterCredentialByHost (VCENTER below). Prompts the module raises inside ' +
        'the child and this script cannot pre-answer: the SNMP v1/v2c community name ' +
        '(2609), PFX passwords, the RADIUS shared secret, OIDC and outbound proxy ' +
        'secrets; the dry run lists them; they keep the run in this console unless ' +
        '-AllowChildPrompts puts them in the windows, one window per child.')
    Write-UiSection 'WHAT REACHES OVF TOOL'
    Write-UiText ('uagdeploy.ps1 itself puts --prop:rootPassword and --prop:adminPassword on ' +
        'ovftool''s command line, and the vi:// locator with the vCenter password in ' +
        'the URL; a process list on the deploying machine shows them while ovftool ' +
        'runs. This script does not change the package: it keeps the secrets out of ' +
        'its own command lines, the administrator''s INI, the transcripts and the logs ' +
        '(scrubbed); the launch copy of the INI holds the vCenter password while its ' +
        'child runs, in a folder restricted to the current user, and is deleted after. ' +
        'The package also writes <name>.cfg, the settings of the new appliance with ' +
        'their passwords in clear (UEM, RADIUS, the extra Admin UI users) and the ' +
        'private keys of its PEM files, and hands it to ovftool: in the folder ' +
        'Omnissa of the application data of the user on Windows, in /tmp/Omnissa on ' +
        'macOS and Linux. The script deletes it after each child. After a script ' +
        'killed outright it stays: the -Resume of a Cycle deletes it once the child ' +
        'has ended, and after a Deploy it is deleted by hand. Since 0.11.22 the ' +
        'script makes or closes /tmp/Omnissa before each child, for the current user ' +
        'alone, and warns when the folder has another owner or is a link. ' +
        'The rest is documented here. -OvfToolPrompts leaves the vCenter password out of ' +
        'the launch copy and lets ovftool ask in the console (serial runs only, in ' +
        'both modes). Since 0.10.0 the child is started with -noSSLVerify, a switch ' +
        'the stock script declares and hands to ovftool as --noSSLVerify (VCENTER ' +
        'below); nothing else of the package is touched.')
    Write-UiSection 'VCENTER'
    Write-UiText ('The script calls the vCenter API for the VM-name lookup, the placement, the ' +
        'shutdown and the power-on of an old VM in place, the rename and check 1. ' +
        'vSphere 7 and 8 answer under /api; a vCenter 6.5 to 6.7 under /rest, tried ' +
        'only when /api/session answers 404 (a refused login is never sent a second ' +
        'time; the 6.x paths are not yet proven in a lab, and a note names the older ' +
        'API whenever a run uses it). An ESXi host has no vCenter API: pass ' +
        '-NoVCenterCheck when the target is a host.')
    Write-UiText ('The certificate of vCenter is NOT verified by default (0.10.0): the ' +
        'script''s vCenter calls accept any certificate, and uagdeploy.ps1 is ' +
        'started with -noSSLVerify, so OVF Tool accepts any certificate too. Most ' +
        'vCenter Servers present a certificate the deploying machine does not ' +
        'trust, and OVF Tool would stop at a fingerprint question. The price: the ' +
        'vCenter credential can reach an impostor answering under the vCenter ' +
        'name. -VerifyVCenterCertificate turns both back to trusted certificates ' +
        'only; every Deploy and Cycle run says which of the two is in effect. With the ' +
        'switch the plan predicts OVF Tool''s fingerprint question as a child prompt ' +
        '(0.10.1; unproven in the lab), so the children stay in this console unless ' +
        '-AllowChildPrompts. ' +
        '-noSSLVerify is passed only when the uagdeploy.ps1 in use declares the ' +
        'parameter (26.09 does); a note says so when it does not. The calls to the ' +
        'appliances are a separate matter: they verify unless -SkipCertificateCheck.')
    Write-UiText ('One vCenter credential never reaches several vCenter servers unnoticed (a ' +
        'wrong host in one INI would receive the password). The servers of a run are ' +
        'the hosts of the INIs'' target lines and -VCenter. -VCenterCredentialByHost ' +
        '@{ ''vc1.example.test'' = $c1; ''vc2.example.test'' = $c2 } names the ' +
        'credential of each; a server not named takes -VCenterCredential, or the one ' +
        'prompted for. When two or more servers would take this one credential, the ' +
        'script asks on a console, once per server and before the first login: ' +
        'vCenter <host>: use the credential of ''<user>'' here? (yes/no). The whole ' +
        'word yes uses it there; no asks for a credential for this server alone. ' +
        'With no console, or with -NoGuide, the run stops before any login, naming ' +
        'the servers and the parameter; a dry run stops the same way. One server in ' +
        'all, or every server but one named in the table, asks nothing and refuses ' +
        'nothing. The list of the logins names the user going to each server. ' +
        'Nothing of a credential is recorded, so a -Resume applies the rule again.')
    Write-UiText ('The vCenter account needs read access to the inventory and whatever OVF ' +
        'Tool needs to deploy; for -InPlace the right to shut a VM down and to power ' +
        'it off and on; for -RenameOld the privilege Virtual machine > Edit ' +
        'inventory > Rename.')
    Write-UiSection 'WORKBOOK COLUMNS'
    Write-UiText ('Fqdn: the MANAGEMENT interface, the NIC answering on 9443 (ip1 on two or ' +
        'three NICs, ip0 on one), never the Internet-facing name or the back-end ' +
        'address; the name must be in the allowed host header list. Name: the ' +
        'appliance label, which also names the files of the row in a run folder: ' +
        'two names giving one file name (uag/1 and uag_1) stop the run (0.11.22), ' +
        'and so does a selected row with a filled cell and no Fqdn. Environment: folder and filter; a blank cell reads ' +
        'Default. Port: default 9443. ' +
        'IniFile: the replacement''s deployment INI (Deploy and Cycle), a kept ' +
        'file. Blank since 0.11.0: the row deploys from an export, its own or the ' +
        'one of the row CloneFrom names (DEPLOYING FROM AN EXPORT above). ' +
        'CloneFrom: the Name of another row; with a blank IniFile the row deploys ' +
        'from the export of this row (a new appliance made like a sibling). ' +
        'Enabled: Y, ' +
        'Yes, True or 1 run the row; N, No, False, 0 or blank leave it out, listed; ' +
        'anything else or a missing column stops the run. AuthMode: JWT (default), ' +
        'Basic, SAML (browser login). IdpGroup: appliances sharing one identity ' +
        'provider, one browser login per group. ' +
        'Order: whole number; rows run in ascending order, blank last. Pair: the ' +
        'block label of Cycle; rows sharing it are replaced together, blocks one ' +
        'after the other. ' +
        'NewName: the VM name of the new appliance. Blank: the name= of the INI. ' +
        'Filled with another name: Deploy and Cycle deploy the VM under it (the ' +
        'prepared INI carries it; the INI itself is not written), and Verify looks ' +
        'for the VM under it. ' +
        'VmName: the vCenter name of the VM being replaced when it differs from Name ' +
        '(blank: Name); read by Deploy and Cycle, ignored by the other modes. Cycle ' +
        '-InPlace shuts this VM down: every selected row of an in-place run is looked ' +
        'up, and a VM not found or powered off refuses the row, as do several VMs ' +
        'under one name; with -RenameOld it is the name the old VM carries before ' +
        'the rename. Deploy and Cycle read the placement of this VM to fill the ' +
        'vSphere keys an INI lacks.')
    Write-UiText ('Override columns (since 0.10.8). A column headed [Section] key, such as ' +
        '[General] ip0 or [Horizon] blastExternalUrl, sets this key for each row ' +
        'whose cell is filled; a blank cell leaves the value of the INI. Deploy ' +
        'and Cycle write the value into the prepared INI (the INI itself is not ' +
        'written; the plan names each value and its column), and Verify reads the ' +
        'INI with it. So one INI may serve several rows, each with its own VM ' +
        'name (NewName), its own addresses and its own names: the way to deploy ' +
        'several new appliances from one template. Refused as a column, before ' +
        'any work: a key holding a password or a secret (the script asks for ' +
        'these, or reads a vault), [General] name (NewName names the VM), a ' +
        'target carrying a password, a source URL carrying a user name. A path ' +
        'in a cell is read as a path in an INI is: a full path, or relative to ' +
        'the uagdeploy folder. With -OvaPath a cell of [General] source is not ' +
        'used.')
    Write-UiText ('A .csv workbook has the same columns and is saved as "CSV UTF-8" (the ' +
        'format of this name in Excel), else a letter outside ASCII is misread. ' +
        'Blanks around a column heading do not count, and an error names the ' +
        'line of the file, empty lines counted (0.11.22).')
    Write-UiSection 'SETTINGS FILE'
    Write-UiText ('Since 0.11.8 a JSON file can hold the defaults a fleet keeps from run to ' +
        'run: uad-settings.json next to the script, read when it is there, or the ' +
        'file -SettingsFile names; -NoSettingsFile reads none. Each key is the ' +
        'name of a parameter. A file may hold paths (Workbook, WorksheetName, ' +
        'OutputRoot, IniFolder, UagDeployScript, OvaPath, BaselineFolder, ' +
        'OvfToolPath, AuditLog, ErrorLog, BrowserProfileDir), VCenter and Browser ' +
        '(as written: a relative browser path is not resolved from the file), ' +
        'whole numbers (ThrottleLimit, TimeoutSec, ChildTimeoutMinutes, ' +
        'BootTimeoutMinutes, ShutdownWaitSeconds, DrainSeconds, ' +
        'CutoverWaitSeconds, ServiceWaitMinutes, VerifyPollSeconds, ' +
        'SignInAnswerMinutes and the three Settle numbers) and the NAMES of vault ' +
        'secrets (SecretName, RootSecretName, AdminSecretName, and ' +
        'AdminUserSecretName as an object). Never a switch and never a secret: ' +
        'an unknown key, a key naming a password, a secret or a token, and a ' +
        'value of the wrong kind each stop the run before any work, naming the ' +
        'key and never its value. A relative path resolves from the folder of ' +
        'the file. A parameter given on the command line wins, a resume takes ' +
        'the values of its run first, and the file wins over the default. The ' +
        'plan lists every value the file gave under Defaults from <file>, the ' +
        'names of vault secrets not shown. The settings file and the grid of ' +
        '-Pick are not yet proven on a live system (NOT-YET-PROVEN.md). ' +
        'A vault name of the file is read only ' +
        'where a row needs its secret, and one this computer cannot read is ' +
        'asked for on a console instead. A value of the file sets off no ' +
        '[ignored] note in a mode which does not read it. The guided walk offers ' +
        'the values of the file as its answers. The manifest records the path of ' +
        'the file, never its content, and AuditLog, ErrorLog and OutputRoot as ' +
        'given ones; a resume reads the file again, from a run folder restricted ' +
        'to the current user (else the file next to the script), so a value ' +
        'changed since applies to the rest of the run.')
    Write-UiSection 'PARAMETERS'
    Write-UiParam '-Mode <name>' 'Export, Verify, Import, Deploy or Cycle. Required unless -Resume names a run; asked for from a list on a console.'
    Write-UiParam '-Workbook <path>' 'The workbook (.xlsx, sheet UAGs; needs the ImportExcel module) or a .csv with the same columns, saved as CSV UTF-8. Asked for on a console when omitted (? opens a Browse window).'
    Write-UiParam '-WorksheetName <n>' 'Sheet to read. Default: UAGs. Recorded in the manifest: -Resume reads the same sheet and refuses another one (letter case aside).'
    Write-UiParam '-OutputRoot <folder>' 'Root of the runs folder. Default: ~/UAG-Automation. Recorded in the manifest when given (on the command line or in the settings file): a -Resume of Deploy or Cycle looks for the earlier exports of a row with no baseline under the same folder.'
    Write-UiParam '-Only <names>' 'Only rows whose Name, Fqdn, IniFile or IniFile name without its extension is listed. Applied before the Enabled column. On -Resume a name must be a row of the run.'
    Write-UiParam '-Pick' 'Every mode: after the workbook, -Environment and the Enabled column select the rows, a picker lists them and exactly the rows marked run (a new run records their Names as -Only, read back by Name alone on -Resume). The picker is the terminal grid of the module Microsoft.PowerShell.ConsoleGuiTools when it is installed (the script never installs it: Install-Module Microsoft.PowerShell.ConsoleGuiTools -Scope CurrentUser), else a numbered list taking 1,3-5 or all. Nothing picked ends the run with exit code 2. On -Resume the picker lists the rows of the run only. Needs a console; not with -Only or -NoGuide. The guided walk asks no rows question with -Pick.'
    Write-UiParam '-Environment <names>' 'Only rows whose Environment is listed, without regard to letter case; a blank Environment cell reads Default, so -Environment Default selects it.'
    Write-UiParam '-Resume <run folder>' 'Continue an earlier run: its mode, workbook and recorded parameters come from manifest.json unless given again (one note lists them), the sheet, the output folder of Deploy and Cycle and the names of the vault secrets among them; appliances already done are skipped after a live re-check. Never taken back: -Apply, -Force and -NoGuide (a resume on a console may answer the questions its run had nobody for, and each run is confirmed on its own), the passwords and the credentials. Only the rows of the run continue: a selected row the run never had is left out with a note. See RUN FOLDER for what a resume refuses.'
    Write-UiParam '-Credential <cred>' 'The UAG local admin credential (unattended runs). Otherwise one prompt per run; a cycle asks only when a row with AuthMode JWT or Basic still has a step on its old appliance.'
    Write-UiParam '-SecretName <name>' 'A PSCredential from a SecretManagement vault. Recorded in the manifest by its name once the secret was read, never the secret: -Resume reads the same secret where a row still needs it, from a run folder restricted to the current user, unless -Credential is given; a secret this computer cannot read is asked for on a console instead (RUN FOLDER). The name prints as (name hidden) unless -ShowSecretNames.'
    Write-UiParam '-ShowSecretNames' 'Every mode: print the names of the vault secrets (-SecretName, -RootSecretName, -AdminSecretName and each entry of -AdminUserSecretName, from the command line, the settings file or the manifest of a resume) where a line names one: in single quotes in a sentence, as the argument itself on a command line. A name prints only once the vault has read its secret in this run: a name the vault could not read, or has not read yet, stays (name hidden), in the text of the vault too, since it may be a password typed into the wrong parameter. By default since 0.11.9 every console line, note, warning, error and record of the run shows (name hidden) in place of such a name, and a text of the vault quoting the name (The secret <name> was not found.) is rewritten the same way; an error says which secret failed by its parameter (-RootSecretName: The secret (name hidden) was not found.); manifest.json alone keeps the names, for -Resume. The user names of -AdminUserSecretName stay visible. A value of a secret, a passcode or a password is never printed, with or without the switch. Recorded in the manifest: -Resume takes it back only from a run folder restricted to the current user (RUN FOLDER), else one note. Not a key of the settings file.'
    Write-UiParam '-Browser <name>' 'AuthMode SAML: the browser for the sign-ins, by name (Chrome, Edge, Firefox, Chromium, Brave, Vivaldi, Opera, Arc, Safari) or as the path of its program. Default: the first found. Windows: Chrome, Edge, Firefox. macOS: Chrome, Edge, Firefox, Chromium, then Safari. Linux: Chrome, Edge, Chromium, Brave, Vivaldi, Opera, Firefox. Chrome, Edge and the Chromium family are driven through their debug port; Firefox needs geckodriver.'
    Write-UiParam '-SharedBrowserProfile' 'AuthMode SAML: one browser for every sign-in of the run, on a temporary profile made for the run and deleted at its end; the later sign-ins open as tabs and ride the session at the identity provider. Opt-in since 0.10.5: the local port the browser is steered through stays open for the whole run, so on a computer several people sign in to, leave it off.'
    Write-UiParam '-BrowserProfileDir <folder>' 'AuthMode SAML: one browser for every sign-in of the run (as -SharedBrowserProfile), on a folder kept for the sign-in browser of this script, used by this run and by later runs and never deleted. A new folder, an empty one, or one an earlier run of this script made; never the profile folder of an installed browser. At the end the cookies of the appliances are deleted from it; what the identity provider keeps stays on the disk, so keep the folder private.'
    Write-UiParam '-FreshBrowserProfile' 'AuthMode SAML: a new, empty browser profile for every sign-in, closed and deleted right after it. The default since 0.10.5; the switch names it and excludes the two above.'
    Write-UiParam '-NoBell' 'No bell of the console when a browser window opens for a sign-in or a question waits for it.'
    Write-UiParam '-SignInAnswerMinutes <n>' 'AuthMode SAML: how long the question after a sign-in nobody finished waits for its first key before the row fails. Default 10; 0 waits with no limit. The time limits of the identity provider itself are not changed by it.'
    Write-UiParam '-SkipCertificateCheck' 'Accept an untrusted admin certificate of an appliance (lab use, and a fresh appliance). The credential can reach an impostor. The vCenter calls follow -VerifyVCenterCertificate.'
    Write-UiParam '-ThrottleLimit <n>' 'Export and Verify: appliances at a time in runspaces, 1-16, default 4 (1 runs in this process). Deploy on Windows: uagdeploy children at a time in separate windows. Cycle on Windows: the same per block, only when given above 1; not given, every child runs in this console.'
    Write-UiParam '-TimeoutSec <n>' 'Per request. Default 120.'
    Write-UiParam '-NoIni' 'Export: leave out the record of the appliance''s own Admin UI INI (<Name>.adminui-export.ini, read through ?format=INI). The JSON, the deployable INI and its side files are written all the same, and a failed read of the record cannot fail the row. Not with -SaveBaseline.'
    Write-UiParam '-Redact' 'Export: replace the value of every known secret key, inside nested objects too, with [REDACTED] in the JSON, the INI and its side files, and hide the user name and password of every URL; such files cannot be imported.'
    Write-UiParam '-AdminUIINI' 'Export: write the byte-exact Admin UI form of the deployable INI instead of the deployable one (file pointers left empty, 2606+ quoting), for comparing against the appliance''s own export.'
    Write-UiParam '-NoCertificates' 'Export: skip the interface chains and the certificate inventory PEMs.'
    Write-UiParam '-NoSamlMetadata' 'Export: skip the SAML metadata documents.'
    Write-UiParam '-SamlSpHostName <h>' 'Export: also save the SP metadata the appliance generates for this external host name (one per SAML edge service, one for admin SAML).'
    Write-UiParam '-IniFolder <folder>' 'Verify, Deploy and Cycle: where a relative IniFile of the workbook resolves. Default: the workbook''s folder.'
    Write-UiParam '-ExpectRelease <YY.MM[.P]>' 'Verify, Deploy and Cycle: the release every selected appliance must report, in place of the release of the OVA its INI names (26.09, or 26.09.1 to require the patch level too). It serves an INI still naming the OVA of another release, an OVA whose file name holds no release, and a Verify row with no INI or with an INI naming no OVA.'
    Write-UiParam '-VerifyPollSeconds <n>' 'Verify, Deploy and Cycle: seconds between the two stats reads, 1-120. Default 10.'
    Write-UiParam '-ServiceWaitMinutes <n>' 'Verify, Deploy and Cycle: how long check 4 waits for two reads in a row, -VerifyPollSeconds apart, with every expected edge service RUNNING, 0-60. Default 10. After a first boot the stats lag the services by a minute or more; a service re-registering after an import drops out of the stats for a while.'
    Write-UiParam '-VCenterCredential <cred>' 'Verify, Deploy and Cycle: the vCenter credential for check 1 (Verify: the INI''s target), the placement discovery, the VM-name lookup, the rename and the launch copy (Deploy and Cycle). Deploy and Cycle prompt once without it. With -NoVCenterCheck, Verify ignores it, and Deploy and Cycle use it only for the launch copies of the children still to run (a resume with no child left needs none). A run naming two or more vCenter servers never sends it to all of them unasked (VCENTER above).'
    Write-UiParam '-VCenterCredentialByHost <hashtable>' 'Verify, Deploy and Cycle: the credential of each vCenter Server, @{ ''<host>'' = <cred> }. A key is a host (every port) or host:port, without regard to letter case; a value is a credential, and the same one may be given for several. A server not named takes -VCenterCredential. Needed with no console when a run names two or more vCenter servers (Verify applies the rule only when -VCenterCredential is given: it never asks for a credential). Never recorded: give it again on -Resume.'
    Write-UiParam '-NoVCenterCheck' 'Verify, Deploy and Cycle: no vCenter lookup, no check 1, no placement discovery. Deploy then replaces a same-named VM without a question (uagdeploy''s --overwrite). Not with -InPlace.'
    Write-UiParam '-VerifyVCenterCertificate' 'Verify, Deploy and Cycle: trusted certificates only for the script''s vCenter calls and for OVF Tool (no -noSSLVerify). Default: the vCenter certificate is not verified (VCENTER above).'
    Write-UiParam '-BaselineFolder <folder>' 'Deploy and Cycle: where the baselines are read, the export a row with a blank IniFile deploys from. Export with -SaveBaseline: where they are written. Default: a folder named baseline next to the workbook.'
    Write-UiParam '-SaveBaseline' 'Export: the export of each row exported becomes its baseline (the one before is kept once as <Name>.previous). When a part of the export could not be read, the baseline stays as it was and the part is named. Not with -NoIni, -Redact or -AdminUIINI.'
    Write-UiParam '-OvaPath <file or URL>' 'Deploy and Cycle: the OVA for [General] source of every selected row, a file or an http(s) URL; the plan names each row whose own source it replaces.'
    Write-UiParam '-VCenter <host[:port]>' 'Deploy and Cycle: the vCenter of the placement discovery for an INI with no target. The host alone: a value with a user name or a password is refused (the credential is -VCenterCredential).'
    Write-UiParam '-DatacenterFolder <path>' 'Deploy and Cycle: the vCenter folder above the datacenter of a built target (Prod/Site A). Not given: asked once per datacenter on a console, the top level otherwise.'
    Write-UiParam '-NoPlacementDiscovery' 'Deploy and Cycle: no placement read from vCenter, so no target, ds, VM folder or network key is filled: a missing target or ds is an error, a missing network key stays as the INI has it (Cycle -InPlace: an error). The source is no part of the placement: -OvaPath still sets it, and a row without one is asked for the OVA on a console; with no console, or with -NoGuide, a missing source is an error.'
    Write-UiParam '-IntelligenceCredentials <hashtable>' 'Deploy and Cycle: the Workspace ONE Intelligence credentials file per settings name, for unattended runs: @{ ''<name>'' = ''<file>'' }.'
    Write-UiParam '-NoIntelligence' 'Deploy and Cycle: leave Workspace ONE Intelligence off when a credentials file is missing (its sections are left out of the prepared INI).'
    Write-UiParam '-UagDeployScript <path>' 'Deploy and Cycle: Omnissa''s uagdeploy.ps1; uagdeploy.psm1 must sit next to it. Asked for on a console when missing.'
    Write-UiParam '-PackageRelease <YY.MM>' 'Deploy and Cycle: the release of the deployment package; an older OVA is refused, a newer one warned about.'
    Write-UiParam '-RootPassword, -AdminPassword <SecureString>' 'Deploy and Cycle: the appliance passwords for every selected INI. Prompted twice when missing.'
    Write-UiParam '-RootSecretName, -AdminSecretName <name>' 'Deploy and Cycle: the same from a SecretManagement vault (SecureString or PSCredential). Recorded in the manifest by their names, never the secrets: -Resume reads the same secrets where its rows still need them, from a run folder restricted to the current user; a secret this computer cannot read is asked for on a console instead (RUN FOLDER). The names print as (name hidden) unless -ShowSecretNames.'
    Write-UiParam '-AdminUserSecretName <hashtable>' 'Deploy and Cycle: the vault secret (SecretManagement, a SecureString or a PSCredential) holding the password of each Admin UI user an INI adds in an [AdminUser] or [AdminUserN] section, @{ ''<user>'' = ''<secret name>'' }. A user not named is asked for once on a console, typed twice; with no console, or with -NoGuide, the dry run stops on it. One password per user name for the whole run, only while a child is still to run for a row naming the user. The module''s policy applies, and a password holding a semicolon or a colon is refused: the module splits on them. The passwords reach each child through an environment variable and the stock -newAdminUserPwd, never a file, a log or a command line. Recorded in the manifest by the names of the secrets read, never the secrets (a name whose secret was not read is not recorded): -Resume reads the same secrets, from a run folder restricted to the current user. Each name prints as (name hidden) unless -ShowSecretNames; the user names stay visible.'
    Write-UiParam '-UemPassword <hashtable>' 'Deploy and Cycle: the UEM console password per section kind, SecureString values: @{ Airwatch = ...; AirwatchTunnelGateway = ...; AirwatchContentGateway = ...; AirwatchSecureEmailGateway = ... }.'
    Write-UiParam '-OvfToolPath <path>' 'Deploy and Cycle: OVF Tool for -VerifyOva. Default per OS; the package itself looks in its own two places only.'
    Write-UiParam '-VerifyOva' 'Deploy and Cycle: ovftool --verifyOnly on each OVA before anything starts (runs OVF Tool locally).'
    Write-UiParam '-AllowOverwrite' 'Deploy and Cycle: replace a VM of the same name in the VM folder the new VM goes to (warning instead of error; since 0.11.7 a VM of the name in another folder needs no switch: OVF Tool leaves it alone, read from the stock script and the OVF Tool options, not yet proven in the lab). Read section 9.2 of the guide first: a new name is the rule, since OVF Tool powers the VM off and deletes it. A cycle never replaces the old VM of another row with it, and the vCenter lookup of a cycle lets it replace only a VM which is powered off: side by side never the old VM of the row; in place also the old VM of the row itself (a replacement under its name) and the VM an earlier attempt of the row left. In place the guard before each launch applies the same rule, and the shutdown step asks it first, so no appliance is shut down for a launch the guard would stop. Not with -RenameOld.'
    Write-UiParam '-AllowAddressInUse' 'Deploy and Cycle: an INI address answering ICMP, 443 or 9443 is a warning instead of an error.'
    Write-UiParam '-AllowPasswordInTarget' 'Deploy and Cycle: a vCenter password inside target= is accepted with a warning.'
    Write-UiParam '-NoAddressProbe' 'Deploy and Cycle: no ICMP or TCP probe of the INI addresses. Cycle -InPlace: also no probe after the old VM is off, the check which finds another host still answering on an address of the row and then powers the old VM on again; with the switch the new appliance is deployed onto its addresses whatever answers there.'
    Write-UiParam '-OvfToolPrompts' 'Deploy and Cycle: no launch copy; ovftool asks for the vCenter password in this console (serial runs only, and an apply needs a console).'
    Write-UiParam '-ChildTimeoutMinutes <n>' 'Deploy and Cycle, separate windows only: a child still running after this long is left running and named, 5-600. Default 120; in a cycle whose windows take prompts (-AllowChildPrompts) 30 is in effect when the parameter is not given. Cycle: a timed-out child stops further launches in its block.'
    Write-UiParam '-AllowChildPrompts' 'Deploy and Cycle on Windows with -ThrottleLimit above 1: the module''s own prompts (SNMP, PFX, RADIUS, OIDC, outbound proxy) are answered in each child''s window instead of keeping the children in this console; with -InPlace an appliance is off while its window waits.'
    Write-UiParam '-TailOrder <Seq|Finish>' 'Cycle: the order of the chains after the children of a block. Seq (default): the row order of the block; the chain of the second row waits for the first row''s child even when its own child finished first. Finish: the order the children finish.'
    Write-UiParam '-BootTimeoutMinutes <n>' 'Deploy and Cycle: how long to wait for the new appliance''s admin API before the verification fails, 1-120. Default 20. In place it also bounds the wait for the old appliance''s admin API after a restore, before the quiesce of -DrainSeconds is taken back.'
    Write-UiParam '-ImportAfterDeploy' 'Cycle: import the export of the old appliance into the new one before the second verification (uagName and quiesceMode set for the new one; the admin SAML guard applies).'
    Write-UiParam '-ManualCutover' 'Cycle: no quiesce change on either appliance; the operator moves the pool by hand after the second verification.'
    Write-UiParam '-IntoService' 'Deploy: after its verification each appliance is put into service: un-quiesced, 200 on its health URL within -CutoverWaitSeconds, the seven checks once more. Kept with the run; also given on a -Resume to finish a run which ended verified and quiesced.'
    Write-UiParam '-StayQuiesced' 'Deploy: leave the appliances quiesced after their verification, with no question. An appliance whose INI sets no quiesceMode=true is in service from its first boot all the same. Not with -IntoService.'
    Write-UiParam '-InService' 'Verify: expect every appliance in service (quiesceMode false, 200 on its health URL), whatever its INI says. Recorded in the manifest: a -Resume with the other value is refused, as is another -ExpectRelease.'
    Write-UiParam '-RetireOld' 'Cycle: print the retirement checklist for the old appliance after the cut-over (or the in-place finish). This script never deletes a VM.'
    Write-UiParam '-CutoverWaitSeconds <n>' 'Cycle, and Deploy with -IntoService or a yes at its one question: the window of each wait after a quiesce change (the overall status, then the health URL), 30-900. Default 300, the five minutes a 2609 appliance can take. Deploy with -StayQuiesced ignores it, and so does a Deploy with neither switch when its one question is not asked (no console, -NoGuide, or no row booting quiesced).'
    Write-UiParam '-InPlace' 'Cycle: replace on the same addresses: shut the old appliance down through vCenter after its export, deploy on its addresses, finish by putting the new one into service (IN PLACE above). Needs the vCenter API; the old VM keeps a different name (or is renamed, -RenameOld) and stays powered off.'
    Write-UiParam '-ShutdownWaitSeconds <n>' 'Cycle with -InPlace: how long the guest shutdown may take before the question of the hard power-off (or the hard stop of -ForcePowerOff), 30-900. Default 180.'
    Write-UiParam '-ForcePowerOff' 'Cycle with -InPlace: a hard power-off without a question when the guest shutdown is refused or not done within -ShutdownWaitSeconds (the behavior of 0.8 and 0.9).'
    Write-UiParam '-RenameOld' 'Cycle with -InPlace: rename each old VM to <its name><suffix> after its export, before its shutdown; the new VM may then take the old name. Not with -AllowOverwrite.'
    Write-UiParam '-OldVmSuffix <text>' 'With -RenameOld: the text added to the old VM''s name. Default -old.'
    Write-UiParam '-DrainSeconds <n>' 'Cycle with -InPlace: quiesce the old appliance, wait for its 503, then this long, before the shutdown, 0-3600. Default 0 (no quiesce; the shutdown at once).'
    Write-UiParam '-FromRun <run folder>' 'Import: an earlier run of this script; the source of each appliance is its export (or its pre-change backup).'
    Write-UiParam '-JsonFolder <folder>' 'Import: a folder holding one <Name>.json per row (the aggregate, as an export writes it). One of -FromRun and -JsonFolder.'
    Write-UiParam '-TestConnection' 'Import, dry run only: GET each appliance, check the answer and preview the identity match. Needs the credential.'
    Write-UiParam '-ContinueOnError' 'Import: the next appliance after a failure. Cycle: the next block after a block with a failed row (never after a review stop or an action-needed row); the import inside a cycle row is unchanged.'
    Write-UiParam '-AllowNewest' 'Import with -JsonFolder: when the recursive search finds more than one <Name>.json, take the newest instead of stopping. Recorded in the manifest: -Resume takes the newest too.'
    Write-UiParam '-ClearQuiesceMode' 'Import: set systemSettings.quiesceMode to false in the body before the PUT. Without it a file exported from a quiesced appliance quiesces the target (a warning is printed either way).'
    Write-UiParam '-AllowAdminSamlChange' 'Import, and Cycle with -ImportAfterDeploy: allow a file which turns admin SAML on, turns it off on an appliance which has it on, points it at another IdP or carries different metadata for the admin IdP. Read IMPORT first.'
    Write-UiParam '-RepairIdpMetadata' 'Export, Import, Deploy and Cycle: re-wrap an IdP signing certificate marked CA:TRUE as CA:FALSE over the same public key (UAG-14582: UAG 26.06 to 26.09.0 drop it from the admin SAML provider; 26.09.1 takes it), in a copy kept in the run folder; the new certificate is valid for ten years and is signed by a key made in memory and discarded. The INI, the metadata file and the exported files are never written. Without it a console is asked once per run; with nobody to ask, Deploy, Cycle and Import refuse the row where the lockout would follow, and Export writes no copy. Read IMPORT and DEPLOY first.'
    Write-UiParam '-AllowCrossAppliance' 'Import: allow a file whose uagName, ip0 or ip1 differ from the appliance (disaster recovery), or which has none of the three to compare. Read IDENTITY MATCH AND DISASTER RECOVERY first.'
    Write-UiParam '-NoSideObjects' 'Import, and Cycle with -ImportAfterDeploy: the aggregate only; no ssh keys through /v1/config/system, no auth-method objects.'
    Write-UiParam '-SettleTimeoutMinutes' 'Import, and Cycle with -ImportAfterDeploy: how long to wait for every edge service to report RUNNING after the PUT, 0-60. Default 10; 0 turns the poll off.'
    Write-UiParam '-SettleStableCount' 'Import, and Cycle with -ImportAfterDeploy: RUNNING polls in a row before the appliance counts as settled, 1-10. Default 2.'
    Write-UiParam '-SettlePollSeconds' 'Import, and Cycle with -ImportAfterDeploy: seconds between stats polls, 5-120. Default 10.'
    Write-UiParam '-Apply' 'Import, Deploy and Cycle: do it. Without it nothing is sent and nothing is created (a dry run).'
    Write-UiParam '-Force' 'Import, Deploy and Cycle with -Apply: skip the confirmation phrase (unattended runs).'
    Write-UiParam '-AuditLog <path>' 'Append-only audit log (file or folder; a folder gets uag-automated-deploy-audit.log). Recorded in the manifest when given (on the command line or in the settings file): -Resume writes to the same log.'
    Write-UiParam '-ErrorLog <path>' 'Error log (file or folder; a folder gets uag-automated-deploy-errors.log). Default since 0.10.3: errors.log in the run folder, from the moment the run folder exists; a dry run writes none unless this parameter is given. Recorded in the manifest when given (on the command line or in the settings file): -Resume writes to the same log.'
    Write-UiParam '-NoConsoleLog' 'Keep no console.log in the run folder. By default every line the console shows is kept there, colors removed and secrets masked (LOGGING below). Recorded in the manifest: -Resume keeps none either.'
    Write-UiParam '-SettingsFile <path>' 'A JSON file of defaults (SETTINGS FILE above) in place of uad-settings.json next to the script. A file not found is an error. Recorded in the manifest by its path: -Resume reads the file again, only from a run folder restricted to the current user (else one note, and the file next to the script).'
    Write-UiParam '-NoSettingsFile' 'Read no settings file, not even uad-settings.json next to the script. Not with -SettingsFile.'
    Write-UiParam '-Guide' 'Start the full walk of questions even with parameters given; a parameter given is not asked for again (GUIDED INPUT above).'
    Write-UiParam '-NoGuide' 'Never ask a guided question; a missing value is an error naming its parameter.'
    Write-UiParam '-NoColor' 'Plain console output, no colors. The script does not read NO_COLOR; OMNISSA_UI_COLOR=0 is the same as the switch, OMNISSA_UI_COLOR=1 forces the colors on even when the output is redirected.'
    Write-UiParam '-Help' 'This help.'
    Write-UiSection 'EXAMPLES'
    Write-UiCaption '# Guided run: every value is asked for, one question at a time; the'
    Write-UiCaption '# dry run is shown, then Run it now? (yes/no)'
    Write-UiCmd './UAG-Automated-Deploy.ps1'
    Write-Host ''
    Write-UiCaption '# Export every enabled appliance, four at a time'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx'
    Write-Host ''
    Write-UiCaption '# The same, and save each export as the baseline its row deploys from'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx `'
    Write-UiCmd '    -SaveBaseline'
    Write-Host ''
    Write-UiCaption '# Upgrade with no INI file: IniFile blank in the workbook, each row'
    Write-UiCaption '# deploys from its baseline; dry run'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Cycle -Workbook ./uags.xlsx `'
    Write-UiCmd '    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `'
    Write-UiCmd '    -OvaPath ~/ova/euc-unified-access-gateway-26.09.0.0_OVF10.ova `'
    Write-UiCmd '    -InPlace -ImportAfterDeploy -RetireOld'
    Write-Host ''
    Write-UiCaption '# Unattended export of one environment with logs, serial'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx `'
    Write-UiCmd '    -Environment Prod -Credential $cred -ThrottleLimit 1 `'
    Write-UiCmd '    -AuditLog ./logs/ -ErrorLog ./logs/'
    Write-Host ''
    Write-UiCaption '# The same with the credential from a vault, and the name of its secret'
    Write-UiCaption '# printed where a line names it (by default it reads (name hidden))'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx `'
    Write-UiCmd '    -SecretName uag-local-admin -ShowSecretNames'
    Write-Host ''
    Write-UiCaption '# Verify a fleet after an upgrade against the INIs named in the workbook'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Verify -Workbook ./uags.xlsx `'
    Write-UiCmd '    -IniFolder ./ini -VerifyPollSeconds 30'
    Write-Host ''
    Write-UiCaption '# Import the export of an earlier run back into the same appliances'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Import -Workbook ./uags.xlsx `'
    Write-UiCmd '    -FromRun ~/UAG-Automation/runs/20261101-090000-export -Apply'
    Write-Host ''
    Write-UiCaption '# Deploy the replacement appliances named in the workbook (dry run first)'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Deploy -Workbook ./uags.xlsx `'
    Write-UiCmd '    -IniFolder ./ini -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `'
    Write-UiCmd '    -PackageRelease 26.09 -VCenterCredential $vc'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Deploy -Workbook ./uags.xlsx `'
    Write-UiCmd '    -IniFolder ./ini -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `'
    Write-UiCmd '    -PackageRelease 26.09 -VCenterCredential $vc -SkipCertificateCheck `'
    Write-UiCmd '    -Apply'
    Write-Host ''
    Write-UiCaption '# Unattended deploy: one OVA for every row, the missing vSphere keys'
    Write-UiCaption '# filled from the placement of the VM each row replaces'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Deploy -Workbook ./uags.xlsx `'
    Write-UiCmd '    -IniFolder ./ini -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `'
    Write-UiCmd '    -OvaPath ~/ova/euc-unified-access-gateway-26.09.0.0_OVF10.ova `'
    Write-UiCmd '    -VCenter vc.example.test -VCenterCredential $vc -NoGuide `'
    Write-UiCmd '    -RootPassword $root -AdminPassword $admin -SkipCertificateCheck `'
    Write-UiCmd '    -Apply -Force'
    Write-Host ''
    Write-UiCaption '# Upgrade a fleet block by block (Pair = block): dry run, then the cycle'
    Write-UiCaption '# (the two members of one load-balanced pair carry two Pair values)'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Cycle -Workbook ./uags.xlsx `'
    Write-UiCmd '    -IniFolder ./ini `'
    Write-UiCmd '    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 -PackageRelease 26.09 `'
    Write-UiCmd '    -VCenterCredential $vc -ImportAfterDeploy -RetireOld'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Cycle -Workbook ./uags.xlsx `'
    Write-UiCmd '    -IniFolder ./ini `'
    Write-UiCmd '    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 -PackageRelease 26.09 `'
    Write-UiCmd '    -VCenterCredential $vc -ImportAfterDeploy -RetireOld `'
    Write-UiCmd '    -SkipCertificateCheck -Apply'
    Write-Host ''
    Write-UiCaption '# Windows: the children of a block in two windows, their prompts answered'
    Write-UiCaption '# there; macOS and Linux: the children run in this console, leave'
    Write-UiCaption '# -ThrottleLimit out'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Cycle -Workbook ./uags.xlsx `'
    Write-UiCmd '    -IniFolder ./ini `'
    Write-UiCmd '    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 -PackageRelease 26.09 `'
    Write-UiCmd '    -VCenterCredential $vc -ImportAfterDeploy -RetireOld `'
    Write-UiCmd '    -ThrottleLimit 2 -AllowChildPrompts -SkipCertificateCheck -Apply'
    Write-Host ''
    Write-UiCaption '# Replace in place: same addresses, a new VM name, the old VM powered off'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Cycle -Workbook ./uags.xlsx `'
    Write-UiCmd '    -Only UAG3,UAG4 -IniFolder ./ini `'
    Write-UiCmd '    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 -PackageRelease 26.09 `'
    Write-UiCmd '    -InPlace -ImportAfterDeploy -RetireOld -SkipCertificateCheck -Apply'
    Write-Host ''
    Write-UiCaption '# Replace in place under the old VM names: each old VM is renamed to'
    Write-UiCaption '# <name>-old before its shutdown and stays powered off as the rollback'
    Write-UiCmd './UAG-Automated-Deploy.ps1 -Mode Cycle -Workbook ./uags.xlsx `'
    Write-UiCmd '    -Only UAG3,UAG4 -IniFolder ./ini `'
    Write-UiCmd '    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 -PackageRelease 26.09 `'
    Write-UiCmd '    -InPlace -RenameOld -ImportAfterDeploy -RetireOld `'
    Write-UiCmd '    -SkipCertificateCheck -Apply'
    Write-Host ''
    Write-UiCaption '# Resume a run after a network outage'
    Write-UiCmd './UAG-Automated-Deploy.ps1 `'
    Write-UiCmd '    -Resume ~/UAG-Automation/runs/20261101-090000-export'
    Write-Host ''
    Write-UiCaption '# Pipeline: the appliances whose export failed in the newest run'
    Write-UiCmd '$run = Get-ChildItem ~/UAG-Automation/runs | Sort-Object Name |'
    Write-UiCmd '    Select-Object -Last 1'
    Write-UiCmd 'Import-Csv (Join-Path $run.FullName results.csv) |'
    Write-UiCmd '    Where-Object Result -eq failed | Format-Table Name, Detail'
    Write-UiSection 'OUTPUT'
    Write-UiText ('results.csv and results.json (Name, Environment, Fqdn, Step, Result, ' +
        'DurationSec, Evidence, Detail, Timestamp, Process), one row per appliance ' +
        'and step of the whole run: after a -Resume the steps of the earlier ' +
        'processes of the run are listed too, read from the state files, with ' +
        'earlier in the column Process. A state file keeps no duration: the ' +
        'DurationSec of such a step is the one the earlier process wrote into its ' +
        'own results, and empty where it wrote none (a process killed outright). ' +
        'In results.csv a cell starting with =, +, - or @ gets an apostrophe in ' +
        'front, so a spreadsheet never runs it as a formula (0.11.22). ' +
        'The table at the end of the run marks the earlier steps the same ' +
        'way. summary.txt: what ran, where each row stands, what failed and what ' +
        'to do next, which file of the run folder answers which question, and the ' +
        'command to resume; plain text for a ticket. Both are written at every ' +
        'end of a run and at every stop the script can still act on (an error, ' +
        'Ctrl+C), never by a dry run. When a row is not done, the console ends ' +
        'with the section What failed: per row the step, the reason, the file to ' +
        'open and what to do next, then the command which resumes the run. ' +
        'state/<Name>.json per appliance; ' +
        'the export files; the verify evidence; the import backups, responses, ' +
        'read-backs and diffs. Exit code 0 when every selected appliance reached the ' +
        'mode''s final state, 1 when any failed, did not settle or read back with ' +
        'differences (Cycle: when any row is not done: failed, stopped for review, ' +
        'needing action or not attempted), 2 when nothing was selected (every row ' +
        'disabled or filtered out, or a workbook with no filled row) or the confirmation ' +
        'phrase was not typed (canceled, nothing changed). A Verify ' +
        'check with no intent (no ' +
        'INI, no -ExpectRelease) is reported, never failed. Console colors: a prompt ' +
        'for the keyboard (a guided question too) is bold purple and the typed entry green; warnings are ' +
        'yellow, failures red, passes green; -NoColor turns them all off (NO_COLOR is ' +
        'not read). OVF ' +
        'Tool''s progress lines are rewritten in place, as uagdeploy.ps1 by hand ' +
        'shows them.')
    Write-UiSection 'LOGGING'
    Write-UiText ('-AuditLog: one key=value line per run, appended; written only when the ' +
        'parameter is given. The error log: every failure and warning with its ' +
        'stage, and the stack of an error, appended; on by default since 0.10.3 as ' +
        'errors.log in the run folder, from the moment the run folder exists (the ' +
        'entries raised before are held and written then; a dry run has no run ' +
        'folder and writes none); -ErrorLog names another file and wins. ' +
        'console.log in the run folder (0.10.3): every line this console shows, ' +
        'colors removed; a question with its typed answer, a password as the word ' +
        '(hidden), never as asterisks; a progress line of OVF Tool once, in its ' +
        'last state; a resume appends under a header line with the date and time; ' +
        '-NoConsoleLog keeps none. A child running in a window of its own is not ' +
        'in it: its transcript under deploy/<Name>/ is the record. run.log in the ' +
        'run folder: one short line per event. Passwords, tokens and the Basic ' +
        'header are masked everywhere, in console.log and summary.txt too. The ' +
        'name of a vault secret reads (name hidden) everywhere but manifest.json ' +
        '(0.11.9; -ShowSecretNames prints it).')
    Write-UiSection 'REQUIREMENTS'
    Write-UiText ('PowerShell 7.3 or later on Windows, macOS or Linux (live deployments ' +
        'have run from Windows and macOS, none from Linux yet); the ImportExcel module ' +
        'for .xlsx input (a .csv needs no module); TCP 9443 to each appliance; a UAG ' +
        'local admin with password login enabled, or AuthMode SAML with a supported ' +
        'browser on this machine and a console; for ' +
        'Verify, TCP 443 to each appliance''s Internet interface (the health URL); for ' +
        'Import, a maintenance window (services restart on apply); for Deploy, Omnissa''s ' +
        'deployment package next to its OVA, OVF Tool where the package looks for it, ' +
        'TCP 443 to vCenter (vSphere 7 or 8; 6.5 to 6.7 through its older API), and ' +
        '9443 to the new appliances'' management addresses; ' +
        'for Cycle, everything Deploy and Import need plus TCP 443 to both health URLs.')
    Write-UiSection 'ABOUT'
    Write-UiText ('Version ' + $script:Version + ' (2026-12-23). The one-script ' +
        'successor of Export-UAGConfigwithini.ps1, Import-UAGConfig.ps1 and ' +
        'Deploy-UAGFromIniList.ps1 (retired with version 0.6.0). Author: Dean ' +
        'Flaming. Contributors: Nguyen Kim (the original scripts the suite grew ' +
        'from), Chad Ingram (testing, and placement discovery, -RenameOld and the ' +
        'vCenter 6.x support, taken from Chad''s UAG-Replace) and Graeme Gordon (the ' +
        'ideas behind the settings file, -Pick and the passwords of the extra Admin ' +
        'UI users, from Graeme''s BulkDeployUAG; ideas only, no code was copied). ' +
        'Thanks to everyone who tested the tool and sent feedback. Unsupported ' +
        'community tool. MIT License, copyright (c) 2026 Dean Flaming and ' +
        'contributors (LICENSE next to the script; README.md). Omnissa, Unified ' +
        'Access Gateway, Workspace ONE, Omnissa Access and Horizon are trademarks ' +
        'of Omnissa, LLC; VMware, vSphere, vCenter and OVF Tool are trademarks of ' +
        'Broadcom Inc. or its subsidiaries. They are named only as the products ' +
        'the tool works with.')
    Write-UiSection 'API DOCUMENTATION'
    Write-UiText 'https://docs.omnissa.com/ (Unified Access Gateway, Deploying and Configuring)'
    Write-UiText 'https://github.com/euc-dev/uag-apis (OpenAPI document of the admin REST API)'
    Write-Host ''
    $script:UiHang = $true
}

# -----------------------------------------------------------------------------
#  Main
# -----------------------------------------------------------------------------
Initialize-UiStyle -Off:$NoColor
# The records of a run (0.10.3, section K). The console log and the error log
# are on by default and live in the run folder; before the run has one, the
# lines of the console and the error entries are held in memory, so a dry
# run, which never gets a run folder, writes neither. -NoConsoleLog keeps no
# console log; -ErrorLog names the error log itself, as before, and nothing
# is held for it.
if (-not $Help) {
    if (-not $NoConsoleLog) { Initialize-UiConsoleLog }
    if ([string]::IsNullOrWhiteSpace($ErrorLog)) { $script:ErrorHeld = [System.Collections.Generic.List[string]]::new() }
}
Show-LaunchNotice
if ($Help) { Show-Help; exit 0 }

$script:AuditPath = $null
$script:ErrorPath = $null
$script:RequestTimeout = $TimeoutSec
$exitCode = 1
$credUser = ''
$runDir = ''
$results = [System.Collections.Generic.List[object]]::new()
$cycleOutcomes = [ordered]@{}   # Cycle: Name -> done, failed, review, actionNeeded, notAttempted, open (the exit rule)
$dispatched = $false            # $true once the mode returned its rows: $results is then complete (0.10.3, the records of the run)
$prepCtx = $null                # Deploy and Cycle: the context of the INI preparation (0.10.0), with its vCenter sessions

try {
    $script:AuditPath = Resolve-LogPath -Value $AuditLog -DefaultName 'uag-automated-deploy-audit.log'
    $script:ErrorPath = Resolve-LogPath -Value $ErrorLog -DefaultName 'uag-automated-deploy-errors.log'
    # ---- Guided input (0.10.0) --------------------
    # A guided question is asked only on a console and without -NoGuide
    # (Test-UagGuide). The full walk starts when the script is run with no
    # parameter at all (the display switches -NoColor and, since 0.11.9,
    # -ShowSecretNames do not count), or with -Guide; outside it only a value the mode needs and the command line
    # lacks is asked for. With no console, or with -NoGuide, nothing is asked
    # and a missing value is the error of 0.9.0.
    $script:UagNoGuide = [bool]$NoGuide
    # 0.11.9: -AdminUserSecretName takes a table and nothing else. The
    # parameter is typed [object], so another value is refused here and never repeated (a string
    # given there may be a password typed by mistake: it is registered with the mask too).
    if ($null -ne $AdminUserSecretName -and $AdminUserSecretName -isnot [System.Collections.IDictionary]) {
        foreach ($v0 in @($AdminUserSecretName)) { if ($v0 -is [string]) { Register-Secret ([string]$v0) } }
        throw "-AdminUserSecretName takes a table, @{ '<user>' = '<secret name>' }; the value given is not one (it is not shown). Nothing was done."
    }
    if ($AdminUserSecretName -is [System.Collections.IDictionary] -and $AdminUserSecretName -isnot [hashtable]) {
        $au1 = @{}; foreach ($k in @($AdminUserSecretName.Keys)) { $au1[$k] = $AdminUserSecretName[$k] }; $AdminUserSecretName = $au1
    }
    # 0.11.9: the names of vault secrets are hidden in every line and record but the manifest
    # (Format-UagSecretName) unless -ShowSecretNames. A resume shows them as its run did: the switch
    # comes back from the manifest (the resume table below), and is read here already, so the lines
    # before the table name the secrets alike.
    # The switch comes back only from a run folder restricted
    # to the current user at this moment (Test-UagFolderOwnerOnly), as a vault name does:
    # whoever can write a run folder could turn the names on. Else it
    # stays off, and one note (with no name in it) says so ($showNamesNotTaken, printed with
    # the note of the vault names below).
    $script:UagShowSecretNames = [bool]$ShowSecretNames
    $showNamesNotTaken = $false
    if ($Resume -and -not $PSBoundParameters.ContainsKey('ShowSecretNames')) {
        try {
            $m1 = Read-UagRunManifest -RunDir $Resume
            if ($m1.parameters.PSObject.Properties['ShowSecretNames'] -and [bool]$m1.parameters.ShowSecretNames) {
                if (Test-UagFolderOwnerOnly -Path ([string](Resolve-Path -LiteralPath $Resume).ProviderPath)) { $script:UagShowSecretNames = $true } else { $showNamesNotTaken = $true }
            }
        } catch { $null = $_ }
    }
    # 0.11.8: the settings file (section W7), read before anything else of the run, so its
    # values stand where a default stands. A parameter given on the command line wins, a
    # resume takes the values of its manifest over the file (below), and the file wins over
    # the default. A resume reads the file its run read, again: the manifest records the path.
    $settingsPath = ''; $settingsUsed = [ordered]@{}; $settingsNote = ''
    if (-not $Help) {
        $recordedSettings = $null
        if ($Resume -and -not $PSBoundParameters.ContainsKey('SettingsFile') -and -not $NoSettingsFile) {
            try {
                $m0 = Read-UagRunManifest -RunDir $Resume
                if ($m0.parameters.PSObject.Properties['SettingsFile']) { $recordedSettings = [string]$m0.parameters.SettingsFile }
            } catch { $recordedSettings = $null }
        }
        # The path a manifest records is read again only from a
        # run folder restricted to the current user (Test-UagFolderOwnerOnly, a live
        # check): whoever can write a run folder could point the path at a file naming other
        # vault secrets. Else one note, which never repeats the path, and the run reads the file
        # next to the script, as a fresh run does.
        $settingsNotTaken = ''
        if ($recordedSettings -and -not (Test-UagFolderOwnerOnly -Path $Resume)) {
            $recordedSettings = $null
            $settingsNotTaken = Get-UagSettingsNotTakenText
        }
        $sp = Resolve-UagSettingsPath -Given $SettingsFile -NoSettingsFile:$NoSettingsFile -Recorded $recordedSettings -ScriptPath $script:ScriptPath
        $settingsPath = [string]$sp.Path; $settingsNote = [string]$sp.Note
        if ($settingsNotTaken) { $settingsNote = $(if ($settingsNote) { "$settingsNotTaken; $settingsNote" } else { $settingsNotTaken }) }
        if ($settingsPath) {
            $fileValues = Read-UagSettingsFile -Path $settingsPath
            foreach ($k in @($fileValues.Keys)) {
                if ($PSBoundParameters.ContainsKey($k)) { continue }
                try { Set-Variable -Name $k -Value $fileValues[$k] }
                catch { throw "the settings file $settingsPath gives '$k' a value the parameter refuses: $(([string]$_.Exception.Message).TrimEnd('.'))." }
                $settingsUsed[$k] = $fileValues[$k]
            }
            # The logs and the request timeout were set from the parameters before the run began.
            if ($settingsUsed.Contains('AuditLog')) { $script:AuditPath = Resolve-LogPath -Value $AuditLog -DefaultName 'uag-automated-deploy-audit.log' }
            if ($settingsUsed.Contains('ErrorLog')) { $script:ErrorPath = Resolve-LogPath -Value $ErrorLog -DefaultName 'uag-automated-deploy-errors.log' }
            if ($settingsUsed.Contains('TimeoutSec')) { $script:RequestTimeout = $TimeoutSec }
        }
    }
    # A service, a container or a scheduler may start the script with no home folder: the default
    # output folder has no place then, and a resume reads the folder of its own run.
    if ([string]::IsNullOrWhiteSpace($OutputRoot)) {
        if (-not $Resume) { throw 'no output folder: the default is a folder in the home folder of the user, and this session has none (HOME is not set). Give -OutputRoot <folder>. Nothing was done.' }
        $OutputRoot = [string](Split-Path -Parent (Split-Path -Parent (Resolve-UagUserPath -Path $Resume)))
    }
    $guideOk = [bool](Test-UagGuide)
    $givenNames = @($PSBoundParameters.Keys | Where-Object { $_ -notin @('NoColor', 'Guide', 'NoGuide', 'ShowSecretNames') -and $_ -notin [System.Management.Automation.PSCmdlet]::CommonParameters })
    $fullWalk = $false
    # Two values are written to the manifest of the run and echoed in the
    # command line of a guided run, so neither may carry a secret. They are
    # judged here, before anything is echoed or recorded and whatever the mode
    # (a switch another mode ignores is recorded all the same), and a value
    # refused is never repeated: -OvaPath as a URL with a user name or a
    # password before its host, -VCenter with anything before an '@' (a pasted
    # vi:// locator, user:password@host). -VCenter is kept as host[:port].
    if ($OvaPath -and (Test-UagUrlUserInfo -Text $OvaPath)) { throw $script:UagOvaUrlSecretText }
    if ($VCenter) {
        $vcAddr = Resolve-UagVCenterAddress -Text $VCenter
        if (-not $vcAddr.Ok) { throw "$($vcAddr.Problem)." }
        $VCenter = [string]$vcAddr.Address
        if ($PSBoundParameters.ContainsKey('VCenter')) { $PSBoundParameters['VCenter'] = $VCenter }
    }
    # Per-host vCenter credentials. The table of
    # -VCenterCredentialByHost is judged here too, before anything is echoed
    # or recorded: a key with a user name, a scheme or a path is refused and
    # never repeated, every value is a credential. Each password is
    # registered for the mask. From here on a vCenter met after the host list
    # was settled never takes the default credential in silence
    # (Resolve-UagVcCredential). Nothing of the table is recorded, so a
    # resume is given it again.
    $script:UagVcRuleOn = $true
    if ($null -ne $VCenterCredentialByHost) {
        $script:UagVcCredByHost = ConvertTo-UagVcCredentialTable -Table $VCenterCredentialByHost
        foreach ($vcOne in @($script:UagVcCredByHost.Values)) { Register-Secret $vcOne.GetNetworkCredential().Password }
    }
    # The sections of the run output (section A): a heading with a rule per
    # part of the run. The first is announced only: a run with no note on its
    # switches prints no heading for them.
    Write-UiRunSection -Title 'Run settings' -Lazy
    if ($Guide -and $NoGuide) { Write-UiNote '  [ignored] -Guide: -NoGuide was given and wins; nothing is asked.' }
    elseif ($Guide -and $Resume) { Write-UiNote '  [ignored] -Guide: a resumed run takes its values from its run folder.' }
    elseif ($Guide -and -not $guideOk) { Write-UiNote '  [ignored] -Guide: this session has no console to ask at; a missing value is an error.' }
    elseif ($guideOk -and -not $Resume -and ($Guide -or $givenNames.Count -eq 0)) { $fullWalk = $true }
    if ($fullWalk) {
        # The answers become the parameters of this run: each is set as if it
        # had been given, so nothing below asks for it a second time.
        $walk = Invoke-UagGuidedWalk -Given $PSBoundParameters -DefaultOutputRoot $OutputRoot -WorksheetName $WorksheetName -Defaults $settingsUsed
        foreach ($k in @($walk.Answers.Keys)) {
            $v = $walk.Answers[$k]
            if ($v -is [bool]) { $v = [switch]$v }
            Set-Variable -Name $k -Value $v
            $PSBoundParameters[$k] = $v
            # An answer replaces the value of the settings file, so the list of the file's values leaves it out.
            if ($settingsUsed.Contains($k)) { $settingsUsed.Remove($k) }
        }
        Write-UagGuideCommandLine -Parameters $walk.Parameters -DryRun:($Mode -in @('Import', 'Deploy', 'Cycle') -and -not $Apply) -Section 'Command line'
        if ($walk.PickNote) { Write-UiNote $walk.PickNote }
        Write-UiRunSection -Title 'Run settings' -Lazy
    }
    # -DatacenterFolder given (an empty value means the top level, without a
    # question), on the command line or by the run being resumed.
    $datacenterFolderGiven = $PSBoundParameters.ContainsKey('DatacenterFolder')

    # ---- Mode and resume ------------------------------------------------------
    $resuming = $false
    $manifest = $null
    # The cycle in blocks (0.9.0):
    # -ThrottleLimit counts in a cycle only when given on the command line (or
    # recorded as given by the run being resumed); the unbound default of 4
    # keeps every child of a cycle in this console. -ChildTimeoutMinutes has
    # an effective default of 30 in a cycle whose windows take prompts,
    # so whether it was given is kept as well.
    # 0.11.8: a value of the settings file counts as given here, so a cycle reads its limit.
    $throttleBound = $PSBoundParameters.ContainsKey('ThrottleLimit') -or $settingsUsed.Contains('ThrottleLimit')
    $childTimeoutBound = $PSBoundParameters.ContainsKey('ChildTimeoutMinutes') -or $settingsUsed.Contains('ChildTimeoutMinutes')
    $manifestBlocks = @()
    $manifestHost = [Environment]::MachineName
    $manifestWindows = $null
    $intelRestored = $false      # -IntelligenceCredentials taken back from the manifest of a resumed run (0.10.1)
    $vaultFromManifest = @()     # 0.11.6: the vault names a resume took back from its run, not given on its command line
    $adminUserFromManifest = $false   # 0.11.8: -AdminUserSecretName taken back from the manifest of a resumed run
    if ($Resume) {
        if (-not (Test-Path -LiteralPath $Resume -PathType Container)) { throw "run folder not found: $Resume" }
        $runDir = (Resolve-Path -LiteralPath $Resume).ProviderPath
        $manifest = Read-UagRunManifest -RunDir $runDir
        if ($Mode -and $Mode -ne $manifest.mode) { throw "-Mode $Mode does not match the run's mode $($manifest.mode); leave -Mode out with -Resume" }
        $Mode = $manifest.mode
        # The workbook of the run, whatever the settings file names: only a -Workbook typed on the
        # resume is another one, and is compared with the run's below.
        $workbookFromManifest = $false
        if (-not $PSBoundParameters.ContainsKey('Workbook') -and [string]$manifest.workbook.path) {
            $Workbook = [string]$manifest.workbook.path; $workbookFromManifest = $true
            if ($settingsUsed.Contains('Workbook')) { $settingsUsed.Remove('Workbook') }
        }
        $resuming = $true
        $mp = $manifest.parameters
        # 0.10.1: a resume continues its run, so a switch
        # deciding how the run replaces the appliances cannot change half way.
        # Given again with the run's own value it is accepted; given with the
        # other value it is refused before anything is done. -ManualCutover of
        # an in-place run is left to its [ignored] note (in place has no
        # cut-over, and the manifest records it off).
        $contra = [System.Collections.Generic.List[string]]::new()
        if ($Mode -eq 'Cycle') {
            $wasInPlace = [bool]($mp.PSObject.Properties['InPlace'] -and [bool]$mp.InPlace)
            foreach ($pn in 'InPlace', 'RenameOld', 'ManualCutover', 'ImportAfterDeploy') {
                if (-not $PSBoundParameters.ContainsKey($pn)) { continue }
                if ($pn -eq 'ManualCutover' -and $wasInPlace) { continue }
                $rec = [bool]($mp.PSObject.Properties[$pn] -and [bool]$mp.$pn)
                $giv = [bool]$PSBoundParameters[$pn]
                if ($giv -ne $rec) { $contra.Add("-$pn$(if (-not $giv) { ':$false' }) (the run was started $(if ($rec) { 'with' } else { 'without' }) it)") }
            }
            # 0.11.7: -NoVCenterCheck added to a cycle started without it,
            # while a state file of the run holds VMs the run kept outside the folder of a new VM (nameSeen kept or
            # keptBefore): without the lookup nothing keeps OVF Tool off them. A run folder whose manifest does not
            # record the switch is not judged.
            if ([bool]$NoVCenterCheck -and $mp.PSObject.Properties['NoVCenterCheck'] -and -not [bool]$mp.NoVCenterCheck) {
                $keptRows = @(@(Get-UagRunStates -RunDir $runDir) | Where-Object {
                    $ns0 = Get-UagProp $_ 'nameSeen'
                    $null -ne $ns0 -and @(@(@(Get-UagProp $ns0 'kept')) + @(@(Get-UagProp $ns0 'keptBefore')) | Where-Object { $_ }).Count -gt 0 } | ForEach-Object { [string](Get-UagProp $_ 'name') })
                if ($keptRows.Count -gt 0) { $contra.Add("-NoVCenterCheck (the run was started without it, and a resume of this run folder needs the vCenter lookup to protect the VMs it kept for $($keptRows -join ', '))") }
            }
        }
        # 0.11.6: the three switches deciding what an export holds
        # cannot change half way either. The manifest is written once, and a later Deploy or
        # Cycle reads it to judge the run folder (Get-UagRunExportVerdict): a row exported by a
        # resume with -Redact stood in a run folder its manifest calls complete. A switch the
        # manifest does not record (a run folder of an old version) is not judged.
        if ($Mode -eq 'Export') {
            foreach ($pn in 'Redact', 'AdminUIINI', 'NoIni') {
                if (-not $PSBoundParameters.ContainsKey($pn) -or -not $mp.PSObject.Properties[$pn]) { continue }
                $rec = [bool]$mp.$pn
                $giv = [bool]$PSBoundParameters[$pn]
                if ($giv -ne $rec) { $contra.Add("-$pn$(if (-not $giv) { ':$false' }) (the run was started $(if ($rec) { 'with' } else { 'without' }) it)") }
            }
        }
        # 0.11.22: the two parameters deciding what a Verify judges its appliances against. A resume
        # passes over the rows verified earlier in the run, so with another expectation they stood as
        # verified against one nobody compared them with.
        if ($Mode -eq 'Verify') {
            if ($PSBoundParameters.ContainsKey('InService') -and $mp.PSObject.Properties['InService']) {
                $rec = [bool]$mp.InService
                $giv = [bool]$InService
                if ($giv -ne $rec) { $contra.Add("-InService$(if (-not $giv) { ':$false' }) (the run was started $(if ($rec) { 'with' } else { 'without' }) it)") }
            }
            if ($PSBoundParameters.ContainsKey('ExpectRelease') -and $mp.PSObject.Properties['ExpectRelease']) {
                $rec = ([string]$mp.ExpectRelease).Trim()
                if (([string]$ExpectRelease).Trim() -ne $rec) { $contra.Add("-ExpectRelease $ExpectRelease (the run was started $(if ($rec) { "with $rec" } else { 'without it' }))") }
            }
        }
        if ($contra.Count -gt 0) { throw "-Resume: $($contra -join '; ') contradicts the run being resumed, whose switches decide $(switch ($Mode) { 'Export' { 'what the exports of its rows hold' } 'Verify' { 'what its appliances are judged against' } default { 'how its appliances are replaced' } }). Leave the switch out (the run's value comes back from its manifest), or start a new run. Nothing was done." }
        # 0.10.1: every parameter the manifest recorded
        # comes back unless given again, in every mode, by one table
        # ($script:UagResumeParameters, section W6); one note lists what came
        # back. The passwords, the credentials, -Apply and -Force are given
        # again on every resume.
        $current = @{}
        foreach ($e in $script:UagResumeParameters) { $current[$e.N] = Get-Variable -Name $e.N -ValueOnly -ErrorAction SilentlyContinue }
        $restored = @(Get-UagResumeRestore -Mode $Mode -Recorded $mp -Bound @($PSBoundParameters.Keys) -Current $current)
        # 0.11.6: the name of a vault secret comes back only from a run folder restricted
        # to the current user at this moment (Test-UagFolderOwnerOnly, a live check). Whoever can
        # write a run folder could name another secret of this vault in its manifest. Else the name
        # stays out, one note names the parameter, and the resume goes on as 0.11.5 did.
        $vaultNotTaken = @($restored | Where-Object { $_.Name -in @('SecretName', 'RootSecretName', 'AdminSecretName') } | ForEach-Object { "-$($_.Name)" })
        if ($vaultNotTaken.Count -gt 0 -and (Test-UagFolderOwnerOnly -Path $runDir)) { $vaultNotTaken = @() }
        if ($vaultNotTaken.Count -gt 0) { $restored = @($restored | Where-Object { $_.Name -notin @('SecretName', 'RootSecretName', 'AdminSecretName') }) }
        # 0.11.9: -ShowSecretNames under the same rule (decided above).
        if (@($restored | Where-Object { $_.Name -eq 'ShowSecretNames' }).Count -gt 0 -and -not (Test-UagFolderOwnerOnly -Path $runDir)) {
            $restored = @($restored | Where-Object { $_.Name -ne 'ShowSecretNames' }); $showNamesNotTaken = $true; $script:UagShowSecretNames = $false
        }
        # 0.11.22: a run folder others can write says so on every resume, and the values of its
        # manifest which name a program or a host are shown and taken back only on the whole word
        # yes; with nobody to ask they stay out and are given again.
        $openFolderText = ''; $placesNotTaken = @()
        if (-not (Test-UagFolderOwnerOnly -Path $runDir)) {
            $openFolderText = Get-UagOpenRunFolderText -Mode $Mode
            $places = @(@(if ($workbookFromManifest) { [pscustomobject]@{ Name = 'Workbook'; Value = $Workbook } }) + @($restored | Where-Object { Test-UagResumePlace -Entry $_ }))
            if ($places.Count -gt 0) {
                $takePlaces = $false
                if ($guideOk) {
                    Write-UiNote "  [warn] $openFolderText."
                    $openFolderText = ''
                    Write-UiText '  Its manifest names, for this resume:'
                    foreach ($x in $places) { Write-UiText "    -$($x.Name)  $(Hide-UagUrlUserInfo -Value ([string]$x.Value))" }
                    $takePlaces = [bool](Read-UiYesNo -Prompt 'Take these values back?' -Explicit)
                }
                if (-not $takePlaces) {
                    $placesNotTaken = @($places | ForEach-Object { "-$($_.Name)" })
                    $restored = @($restored | Where-Object { -not (Test-UagResumePlace -Entry $_) })
                    # What the resume cannot do without: the workbook, and the source of an import.
                    # For Deploy and Cycle the certificate switch too: without it the run would take an
                    # appliance down for a replacement whose self-signed certificate it then refuses.
                    $needed = @($placesNotTaken | Where-Object { $_ -in @('-Workbook', '-FromRun', '-JsonFolder') -or ($_ -eq '-SkipCertificateCheck' -and $Mode -in @('Deploy', 'Cycle')) })
                    if ($needed.Count -gt 0) { throw "-Resume: the run folder is not restricted to the current user, so whoever can write it could have changed what its manifest names. $($needed -join ' and ') $(if ($needed.Count -eq 1) { 'is' } else { 'are' }) not taken back: give $(if ($needed.Count -eq 1) { 'it' } else { 'them' }) again on this resume$(if ($placesNotTaken.Count -gt $needed.Count) { ", with $(@($placesNotTaken | Where-Object { $_ -notin $needed }) -join ', ') where the run needs $(if ($placesNotTaken.Count - $needed.Count -eq 1) { 'it' } else { 'them' })" })$(if ($needed -contains '-SkipCertificateCheck') { '; -SkipCertificateCheck:$false verifies the certificates of the appliances instead' }). Nothing was done." }
                }
            }
        }
        foreach ($x in $restored) { Set-Variable -Name $x.Name -Value $x.Value }
        $restoredNames = @($restored | ForEach-Object { $_.Name })
        # 0.11.8: a value of the run being resumed wins over the settings file.
        foreach ($rn in $restoredNames) { if ($settingsUsed.Contains($rn)) { $settingsUsed.Remove($rn) } }
        $resumedOnly = ($restoredNames -contains 'Only')
        # 0.11.6: a vault name taken back is read where the rest of the run needs its
        # credential, never because it is there (credentials by need, 0.10.4).
        $vaultFromManifest = @($restoredNames | Where-Object { $_ -in @('SecretName', 'RootSecretName', 'AdminSecretName') })
        # The run's own logs and request timeout, when they came back.
        if ($restoredNames -contains 'AuditLog') { $script:AuditPath = Resolve-LogPath -Value $AuditLog -DefaultName 'uag-automated-deploy-audit.log' }
        if ($restoredNames -contains 'ErrorLog') { $script:ErrorPath = Resolve-LogPath -Value $ErrorLog -DefaultName 'uag-automated-deploy-errors.log' }
        if ($restoredNames -contains 'TimeoutSec') { $script:RequestTimeout = $TimeoutSec }
        # 0.10.3: the records of a resumed run (section K). -NoConsoleLog
        # came back with the other switches: the lines held so far are
        # dropped. A resume which is no dry run (Export and Verify have none;
        # the other modes with -Apply) opens the error log and the console
        # log of the run folder here, so a resume refused or failing before
        # its first step is on record too; a resume without -Apply is a dry
        # run and writes nothing, as before.
        if ($NoConsoleLog) { Close-UiConsoleLog }
        if ($Mode -in @('Export', 'Verify') -or $Apply) { Open-UagRunRecords -RunDir $runDir -Mode $Mode -Resumed }
        $restoredShown = [System.Collections.Generic.List[string]]::new()
        foreach ($x in $restored) { if ($x.Name -ne 'Only') { $restoredShown.Add([string]$x.Shown) } }
        if ($Mode -in @('Deploy', 'Cycle')) {
            # 0.10.0: the prepared INIs
            # of the run folder are read again in any case; the placement and
            # Intelligence values serve a row the run has not prepared yet.
            # Since 0.10.1 the manifest holds the
            # -IntelligenceCredentials table, name and file path (a path, never
            # the file's content); a 0.10.0 manifest holds the names only, and
            # the parameter is then needed again.
            if (-not $PSBoundParameters.ContainsKey('IntelligenceCredentials') -and $mp.PSObject.Properties['IntelligenceCredentials'] -and $mp.IntelligenceCredentials -is [pscustomobject]) {
                $restoredIntel = [ordered]@{}
                foreach ($ip in $mp.IntelligenceCredentials.PSObject.Properties) { if ([string]$ip.Value) { $restoredIntel[[string]$ip.Name] = [string]$ip.Value } }
                if ($restoredIntel.Count -gt 0) {
                    $IntelligenceCredentials = $restoredIntel; $intelRestored = $true
                    $restoredShown.Add("-IntelligenceCredentials (the files of $(@($restoredIntel.Keys) -join ', '))")
                }
            }
            if (-not $PSBoundParameters.ContainsKey('DatacenterFolder') -and $mp.PSObject.Properties['DatacenterFolderGiven'] -and [bool]$mp.DatacenterFolderGiven) { $datacenterFolderGiven = $true }
            # 0.11.8: the vault secret names of the [AdminUserN] users, user -> secret name, never a
            # secret. As every vault name: taken back only from a run folder
            # restricted to the current user, else one note and the question where a row needs it.
            if (-not $PSBoundParameters.ContainsKey('AdminUserSecretName') -and $mp.PSObject.Properties['AdminUserSecretName'] -and $mp.AdminUserSecretName -is [pscustomobject]) {
                $restoredAu = @{}
                foreach ($ap in $mp.AdminUserSecretName.PSObject.Properties) { if ([string]$ap.Value) { $restoredAu[[string]$ap.Name] = [string]$ap.Value } }
                if ($restoredAu.Count -gt 0) {
                    if (Test-UagFolderOwnerOnly -Path $runDir) {
                        $AdminUserSecretName = $restoredAu; $adminUserFromManifest = $true
                        # The table of the run wins over the file, which the plan then does not list.
                        if ($settingsUsed.Contains('AdminUserSecretName')) { $settingsUsed.Remove('AdminUserSecretName') }
                        $restoredShown.Add("-AdminUserSecretName (the secrets of $(@($restoredAu.Keys | Sort-Object) -join ', '))")
                    } else { Write-UiNote "  [note] $(Get-UagVaultNotTakenText -Parameters @('-AdminUserSecretName'))" }
                }
            }
            # Deploy: -ThrottleLimit and -ChildTimeoutMinutes with the flags
            # saying whether the run was given them (a cycle reads them below,
            # from a run folder of 0.9.0 or later only).
            if ($Mode -eq 'Deploy') {
                # A value of the settings file counts as given for a cycle, but
                # the value of the run being resumed wins over it (the rule of every resumed value).
                if (-not $PSBoundParameters.ContainsKey('ThrottleLimit') -and $mp.PSObject.Properties['ThrottleLimit'] -and ([string]$mp.ThrottleLimit) -match '^\d{1,2}$' -and [int]$mp.ThrottleLimit -ge 1 -and [int]$mp.ThrottleLimit -le 16) {
                    if ([int]$mp.ThrottleLimit -ne $ThrottleLimit) { $restoredShown.Add("-ThrottleLimit $([int]$mp.ThrottleLimit)") }
                    $ThrottleLimit = [int]$mp.ThrottleLimit
                    $throttleBound = [bool]($mp.PSObject.Properties['ThrottleLimitBound'] -and [bool]$mp.ThrottleLimitBound)
                    if ($settingsUsed.Contains('ThrottleLimit')) { $settingsUsed.Remove('ThrottleLimit') }
                }
                if (-not $PSBoundParameters.ContainsKey('ChildTimeoutMinutes') -and $mp.PSObject.Properties['ChildTimeoutMinutes'] -and ([string]$mp.ChildTimeoutMinutes) -match '^\d{1,3}$' -and [int]$mp.ChildTimeoutMinutes -ge 5 -and [int]$mp.ChildTimeoutMinutes -le 600) {
                    if ([int]$mp.ChildTimeoutMinutes -ne $ChildTimeoutMinutes) { $restoredShown.Add("-ChildTimeoutMinutes $([int]$mp.ChildTimeoutMinutes)") }
                    $ChildTimeoutMinutes = [int]$mp.ChildTimeoutMinutes
                    $childTimeoutBound = [bool]($mp.PSObject.Properties['ChildTimeoutMinutesGiven'] -and [bool]$mp.ChildTimeoutMinutesGiven)
                    if ($settingsUsed.Contains('ChildTimeoutMinutes')) { $settingsUsed.Remove('ChildTimeoutMinutes') }
                }
            }
        }
        if ($Mode -eq 'Cycle') {
            if ($InPlace -and -not $mp.PSObject.Properties['ForcePowerOff'] -and -not $PSBoundParameters.ContainsKey('ForcePowerOff')) {
                # A run folder written before 0.10.0: the run was started
                # with the automatic hard stop of 0.8 and 0.9, and its resume keeps it.
                $ForcePowerOff = [switch]$true
                $startedBy = if ($manifest.PSObject.Properties['version'] -and [string]$manifest.version) { [string]$manifest.version } else { 'an earlier version' }
                Write-UiNote "  [note] the run folder was written by $startedBy, before the question of the hard power-off: this resume keeps the automatic hard stop the run started with, as with -ForcePowerOff"
            }
            if ($mp.PSObject.Properties['Blocks']) {
                # A run folder of 0.9.0 or later: the block switches come back too
                # (a resume typed without -ThrottleLimit must not move the children
                # between the windows and this console mid-run).
                $manifestBlocks = @($mp.Blocks | Where-Object { $_ })
                if (-not $PSBoundParameters.ContainsKey('ThrottleLimit') -and $mp.PSObject.Properties['ThrottleLimitBound'] -and [bool]$mp.ThrottleLimitBound -and $mp.PSObject.Properties['ThrottleLimit'] -and [int]$mp.ThrottleLimit -ge 1) {
                    $ThrottleLimit = [int]$mp.ThrottleLimit; $throttleBound = $true
                    if ($settingsUsed.Contains('ThrottleLimit')) { $settingsUsed.Remove('ThrottleLimit') }
                    $restoredShown.Add("-ThrottleLimit $ThrottleLimit")
                }
                if (-not $PSBoundParameters.ContainsKey('ChildTimeoutMinutes') -and $mp.PSObject.Properties['ChildTimeoutMinutes'] -and [int]$mp.ChildTimeoutMinutes -ge 5) {
                    $ChildTimeoutMinutes = [int]$mp.ChildTimeoutMinutes
                    $childTimeoutBound = ($mp.PSObject.Properties['ChildTimeoutMinutesGiven'] -and [bool]$mp.ChildTimeoutMinutesGiven)
                    if ($settingsUsed.Contains('ChildTimeoutMinutes')) { $settingsUsed.Remove('ChildTimeoutMinutes') }
                    if ($childTimeoutBound) { $restoredShown.Add("-ChildTimeoutMinutes $ChildTimeoutMinutes") }
                }
                if ($mp.PSObject.Properties['Windows']) { $manifestWindows = [bool]$mp.Windows }
            } else {
                # A run folder written by 0.8.x: no block list, no
                # bound flag; the blocks are recomputed from the selected rows
                # and the new switches take their defaults.
                $mv = if ($manifest.PSObject.Properties['version']) { [string]$manifest.version } else { 'an earlier version' }
                Write-UiNote "  [note] the run folder was written by $mv; the blocks are computed from the selected rows and the new cycle switches take their defaults"
            }
        }
        if ($manifest.PSObject.Properties['host'] -and [string]$manifest.host) { $manifestHost = [string]$manifest.host }
        # 0.10.3: the start of the run in one form here and in the confirmation of a resume (Get-UagRunStartText;
        # the date had been printed in the form of the machine's culture).
        Write-UiInfo "  Resuming run $runDir (mode $Mode, started $(Get-UagRunStartText -Started $manifest.started))"
        # The selection of the run comes back from the manifest unless given
        # again (0.8.13, seen live: a resume without -Only re-read every
        # enabled row of the workbook and refused on a row the run never had).
        if ($resumedOnly) { Write-UiNote "  [resume] -Only from the run: $($Only -join ', ')" }
        if ($restoredShown.Count -gt 0) { Write-UiNote "  [resume] from the run, not given again: $($restoredShown -join ', ')" }
        # The vault names left where they are, and what to do.
        if ($vaultNotTaken.Count -gt 0) { Write-UiNote "  [note] $(Get-UagVaultNotTakenText -Parameters $vaultNotTaken)" }
        if ($showNamesNotTaken) { Write-UiNote "  [note] $(Get-UagShowNamesNotTakenText)" }
        if ($openFolderText) { Write-UiNote "  [warn] $openFolderText." }
        if ($placesNotTaken.Count -gt 0) { Write-UiNote "  [note] $(Get-UagPlacesNotTakenText -Parameters $placesNotTaken)." }
    }
    # A vault name of the settings file is read by need, as a
    # name taken back from a manifest is (credentials by need): never because it is there, and a
    # secret this computer cannot read is one note and the question on a console, an error only with
    # nobody to ask. A name given on the command line keeps the error of the vault. On a resume a
    # name of the manifest wins over the file (removed from $settingsUsed above); a name of the file
    # equal to the one of the manifest stays the file's.
    foreach ($vn in 'SecretName', 'RootSecretName', 'AdminSecretName', 'AdminUserSecretName') {
        if (-not $settingsUsed.Contains($vn)) { continue }
        $script:UagVaultNameOrigin[$vn] = "the settings file $settingsPath"
        if ($vn -eq 'AdminUserSecretName') { $adminUserFromManifest = $true }
        elseif ($vaultFromManifest -notcontains $vn) { $vaultFromManifest = @(@($vaultFromManifest) + $vn) }
    }
    # 0.11.8: the values the settings file gave this run, by key; the names of vault secrets are not shown.
    if ($settingsNote) { Write-UiNote "  [note] $settingsNote" }
    if ($settingsUsed.Count -gt 0) {
        Write-UiRunSection -Title "Defaults from $settingsPath"
        foreach ($k in @($settingsUsed.Keys)) { Write-UiText "  $k = $(Format-UagSettingsValue -Value $settingsUsed[$k] -Key $k)" }
        Write-UiText '  A parameter given on the command line wins over the file; a resume takes the values of its run first.'
    } elseif ($settingsPath) { Write-UiNote "  [note] the settings file $settingsPath gives this run no value (every key it holds was given on the command line$(if ($resuming) { ' or comes from the run being resumed' }))." }
    if ([string]::IsNullOrWhiteSpace($Mode)) {
        if (-not $guideOk) { throw 'No mode: pass -Mode Export, Verify, Import, Deploy or Cycle, or -Resume <run folder>.' }
        $Mode = Read-UagGuidedMode
    }
    $modeKey = ($script:Modes.Keys | Where-Object { $_ -ieq $Mode } | Select-Object -First 1)
    if (-not $modeKey) { throw "unknown mode '$Mode'; valid: $($script:Modes.Keys -join ', ')" }
    $Mode = $modeKey
    if ($script:Modes[$Mode] -gt $script:Phase) {
        throw "-Mode $Mode is not part of this version."
    }

    # ---- Switch dependencies and conflicts -----------------------------------------
    # 0.10.4: the browser of the SAML sign-ins (section D). -Browser is a name or a path and is
    # judged here, before any work; the profile of the run's browser is one of three kinds, and
    # -BrowserProfileDir never names the profile folder of an installed browser.
    $Browser = Resolve-UagBrowserArgument -Browser $Browser
    # 0.10.5: the default is a browser per sign-in, as before 0.10.4, its debug port open for the
    # seconds of a sign-in alone. One browser for the whole run is asked for with
    # -SharedBrowserProfile (a temporary profile) or with -BrowserProfileDir (a kept folder).
    # -FreshBrowserProfile names the default.
    if ($FreshBrowserProfile -and ($BrowserProfileDir -or $SharedBrowserProfile)) { throw '-FreshBrowserProfile excludes -SharedBrowserProfile and -BrowserProfileDir: a new profile for every sign-in (the default), or one browser for the whole run.' }
    $script:UagSamlProfileMode = 'Fresh'; $script:UagSamlProfileGiven = ''
    if ($BrowserProfileDir) {
        $script:UagSamlProfileGiven = Resolve-UagBrowserProfileDir -Path $BrowserProfileDir
        $script:UagSamlProfileMode = 'Kept'
        $BrowserProfileDir = $script:UagSamlProfileGiven
    } elseif ($SharedBrowserProfile) { $script:UagSamlProfileMode = 'Run' }
    $script:UagNoBell = [bool]$NoBell
    $script:UagSignInAnswerMinutes = [int]$SignInAnswerMinutes
    $script:UagSamlProfile = $null; $script:UagSamlProfileOff = ''; $script:UagSamlBrowserChoice = $null
    # 0.11.8: -Pick opens a picker over the selected rows, so it needs somebody at a console, and
    # it is one way to name the rows: -Only is the other.
    if ($Pick) {
        if ($PSBoundParameters.ContainsKey('Only')) { throw '-Pick and -Only exclude each other: name the rows with -Only, or pick them with -Pick. Nothing was done.' }
        if (-not (Test-UagGuide)) { throw "-Pick needs a console to pick the rows at$(if ($script:UagNoGuide) { ', and -NoGuide asks nothing' }); name the rows with -Only instead. Nothing was done." }
    }
    if ($Mode -in @('Export', 'Verify')) {
        if ($Apply) { Write-UiNote "  [ignored] -Apply: $Mode changes nothing." }
        if ($Force) { Write-UiNote "  [ignored] -Force: $Mode asks for no confirmation." }
    }
    # 0.11.0: the baseline (the export of each appliance the administrator saved as right). An
    # Export writes it with -SaveBaseline; Deploy and Cycle read it for a row with a blank IniFile.
    # A baseline is what a later run deploys from, so it must be the complete, deployable export.
    if ($SaveBaseline) {
        if ($Mode -ne 'Export') { Write-UiNote '  [ignored] -SaveBaseline: an Export switch (run -Mode Export -SaveBaseline to save the export of each appliance as its baseline).' }
        elseif ($NoIni -or $Redact -or $AdminUIINI) { throw '-SaveBaseline keeps the complete, deployable export of each appliance: it cannot be combined with -NoIni, -Redact or -AdminUIINI. Nothing was done.' }
    }
    # A value of the settings file sets off no [ignored] note.
    if ($BaselineFolder -and -not $settingsUsed.Contains('BaselineFolder')) {
        if ($Mode -in @('Verify', 'Import')) { Write-UiNote '  [ignored] -BaselineFolder: read by Deploy and Cycle, written by Export with -SaveBaseline.' }
        elseif ($Mode -eq 'Export' -and -not $SaveBaseline) { Write-UiNote '  [ignored] -BaselineFolder: an Export writes a baseline only with -SaveBaseline.' }
    }
    if ($Mode -ne 'Export') {
        # Import names -Redact and -AdminUIINI in a note of its own (its backup is
        # always complete), so they are listed here for the other modes only
        # (0.10.1: Cycle printed -Redact twice).
        foreach ($sw in @(@{ N = '-NoIni'; V = [bool]$NoIni }, @{ N = '-Redact'; V = ([bool]$Redact -and $Mode -ne 'Import') }, @{ N = '-AdminUIINI'; V = ([bool]$AdminUIINI -and $Mode -ne 'Import') },
                          @{ N = '-NoCertificates'; V = [bool]$NoCertificates }, @{ N = '-NoSamlMetadata'; V = [bool]$NoSamlMetadata }, @{ N = '-SamlSpHostName'; V = [bool]$SamlSpHostName })) {
            if ($sw.V) { Write-UiNote "  [ignored] $($sw.N): an Export switch." }
        }
    }
    if ($Mode -notin @('Verify', 'Deploy', 'Cycle')) {
        if ($ExpectRelease) { Write-UiNote '  [ignored] -ExpectRelease: a Verify, Deploy or Cycle switch.' }
        if ($PSBoundParameters.ContainsKey('VerifyPollSeconds')) { Write-UiNote '  [ignored] -VerifyPollSeconds: a Verify, Deploy or Cycle switch.' }
        if ($PSBoundParameters.ContainsKey('ServiceWaitMinutes')) { Write-UiNote '  [ignored] -ServiceWaitMinutes: a Verify, Deploy or Cycle switch.' }
        if ($IniFolder -and -not $settingsUsed.Contains('IniFolder')) { Write-UiNote '  [ignored] -IniFolder: a Verify, Deploy or Cycle switch.' }
        if ($VCenterCredential) { Write-UiNote '  [ignored] -VCenterCredential: a Verify, Deploy or Cycle switch (check 1).' }
        if ($null -ne $VCenterCredentialByHost) { Write-UiNote '  [ignored] -VCenterCredentialByHost: a Verify, Deploy or Cycle switch (the vCenter logins).' }
        if ($NoVCenterCheck) { Write-UiNote '  [ignored] -NoVCenterCheck: a Verify, Deploy or Cycle switch.' }
        if ($VerifyVCenterCertificate) { Write-UiNote '  [ignored] -VerifyVCenterCertificate: a Verify, Deploy or Cycle switch (the vCenter calls).' }
    }
    if ($Mode -eq 'Verify' -and $NoVCenterCheck) {
        # 0.10.1: Verify makes no vCenter call with -NoVCenterCheck.
        if ($VCenterCredential) { Write-UiNote '  [ignored] -VCenterCredential: -NoVCenterCheck skips check 1, the one vCenter call of Verify.' }
        if ($null -ne $VCenterCredentialByHost) { Write-UiNote '  [ignored] -VCenterCredentialByHost: -NoVCenterCheck skips check 1, the one vCenter call of Verify.' }
        if ($VerifyVCenterCertificate) { Write-UiNote '  [ignored] -VerifyVCenterCertificate: -NoVCenterCheck makes no vCenter call.' }
    }
    if ($Mode -eq 'Import' -and $PSBoundParameters.ContainsKey('ThrottleLimit')) { Write-UiNote '  [ignored] -ThrottleLimit: Import changes one appliance at a time.' }
    # The vCenter certificate (0.10.0): not verified unless
    # -VerifyVCenterCertificate; -SkipCertificateCheck governs the calls to
    # the appliances only.
    $script:VcSkipCert = -not [bool]$VerifyVCenterCertificate
    $intelFiles = [ordered]@{}
    if ($Mode -notin @('Deploy', 'Cycle')) {
        foreach ($sw in @(@{ N = '-UagDeployScript'; V = [bool]$UagDeployScript }, @{ N = '-PackageRelease'; V = [bool]$PackageRelease }, @{ N = '-RootPassword'; V = [bool]$RootPassword },
                          @{ N = '-AdminPassword'; V = [bool]$AdminPassword }, @{ N = '-RootSecretName'; V = [bool]$RootSecretName }, @{ N = '-AdminSecretName'; V = [bool]$AdminSecretName },
                          @{ N = '-UemPassword'; V = [bool]$UemPassword }, @{ N = '-OvfToolPath'; V = [bool]$OvfToolPath }, @{ N = '-VerifyOva'; V = [bool]$VerifyOva },
                          @{ N = '-AllowOverwrite'; V = [bool]$AllowOverwrite }, @{ N = '-AllowAddressInUse'; V = [bool]$AllowAddressInUse }, @{ N = '-AllowPasswordInTarget'; V = [bool]$AllowPasswordInTarget },
                          @{ N = '-NoAddressProbe'; V = [bool]$NoAddressProbe }, @{ N = '-OvfToolPrompts'; V = [bool]$OvfToolPrompts }, @{ N = '-AllowChildPrompts'; V = [bool]$AllowChildPrompts },
                          @{ N = '-OvaPath'; V = [bool]$OvaPath }, @{ N = '-VCenter'; V = [bool]$VCenter }, @{ N = '-DatacenterFolder'; V = $PSBoundParameters.ContainsKey('DatacenterFolder') },
                          @{ N = '-NoPlacementDiscovery'; V = [bool]$NoPlacementDiscovery }, @{ N = '-IntelligenceCredentials'; V = ($null -ne $IntelligenceCredentials) }, @{ N = '-NoIntelligence'; V = [bool]$NoIntelligence },
                          @{ N = '-AdminUserSecretName'; V = ($null -ne $AdminUserSecretName) })) {
            # A value of the settings file is a default kept for
            # the modes which read it, never a switch given to this run.
            if ($sw.V -and -not $settingsUsed.Contains($sw.N.TrimStart('-'))) { Write-UiNote "  [ignored] $($sw.N): a Deploy or Cycle switch." }
        }
        foreach ($pn in 'ChildTimeoutMinutes', 'BootTimeoutMinutes') { if ($PSBoundParameters.ContainsKey($pn)) { Write-UiNote "  [ignored] -${pn}: a Deploy or Cycle switch." } }
    } else {
        if ($RootPassword -and $RootSecretName)   { Write-UiNote '  [ignored] -RootSecretName: -RootPassword was given and wins.' }
        # 0.11.8: the table of the [AdminUserN] passwords holds names only: a user name and the
        # name of a vault secret per entry. A value of any other kind is refused and never shown.
        if ($null -ne $AdminUserSecretName) {
            foreach ($k in @($AdminUserSecretName.Keys)) {
                $v0 = $AdminUserSecretName[$k]
                if ([string]::IsNullOrWhiteSpace([string]$k) -or $v0 -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$v0)) {
                    if ($v0 -is [string]) { Register-Secret ([string]$v0) }
                    throw "-AdminUserSecretName: each entry is the name of an [AdminUserN] user and the name of a vault secret holding its password, @{ '<user>' = '<secret name>' }; the entry '$([string]$k)' is not (its value is not shown). Nothing was done."
                }
            }
        }
        if ($AdminPassword -and $AdminSecretName) { Write-UiNote '  [ignored] -AdminSecretName: -AdminPassword was given and wins.' }
        # 0.11.6: -NoVCenterCheck stops the script's own vCenter calls, not the password
        # OVF Tool is given: the credential still goes into the launch copy of each INI whose target
        # carries no password (Get-UagLaunchCredential), unless -OvfToolPrompts leaves it to ovftool.
        # Only a child still to run gets a launch copy, so the note claims no use
        # for a resume with nothing left to launch (Get-UagDeployCredentials -NoVCenterCheck).
        if ($NoVCenterCheck -and $VCenterCredential) {
            if ($OvfToolPrompts) { Write-UiNote '  [ignored] -VCenterCredential: -NoVCenterCheck makes no vCenter call, and -OvfToolPrompts leaves the vCenter password to ovftool.' }
            else { Write-UiNote '  [note] -VCenterCredential with -NoVCenterCheck: the script makes no vCenter call (no VM-name lookup, no placement, no check 1); the credential serves only the children still to run, through the launch copy of each INI whose target carries no vCenter password.' }
        }
        if ($null -ne $VCenterCredentialByHost) {
            # The table decides two things: the script's own vCenter logins and the vCenter password of each launch copy.
            if ($NoVCenterCheck -and $OvfToolPrompts) { Write-UiNote '  [ignored] -VCenterCredentialByHost: -NoVCenterCheck makes no vCenter call, and -OvfToolPrompts leaves the vCenter password to ovftool.' }
            elseif ($NoVCenterCheck) { Write-UiNote '  [note] -VCenterCredentialByHost with -NoVCenterCheck: the script makes no vCenter call; the table still decides the vCenter password of each launch copy.' }
            elseif ($OvfToolPrompts) { Write-UiNote '  [note] -VCenterCredentialByHost with -OvfToolPrompts: no vCenter password goes into a launch copy; the table still decides the script''s own vCenter logins.' }
        }
        if ($NoVCenterCheck -and $AllowOverwrite) { Write-UiNote "  [note] -AllowOverwrite: without the vCenter lookup every same-named VM is replaced anyway$(if ($Mode -eq 'Cycle') { '; a cycle still refuses a replacement under a name the workbook gives a VM of any row: its VmName, else its Name, and the name of its deployment (a filled NewName, else name= of its INI), with the switch or without it' })." }
        if ($NoAddressProbe -and $AllowAddressInUse) { Write-UiNote '  [ignored] -AllowAddressInUse: -NoAddressProbe skips the probe.' }
        if ($Force -and -not $Apply) { Write-UiNote '  [ignored] -Force: nothing deploys without -Apply.' }
        # The separate-windows notes hold for both modes (0.9.0). In a cycle the
        # limit counts only when given (the unbound default of 4 must not
        # print the -OvfToolPrompts note or hide the timeout one).
        $limitCounts = ($Mode -eq 'Deploy' -or $throttleBound)
        if ($PSBoundParameters.ContainsKey('ChildTimeoutMinutes') -and (-not $limitCounts -or $ThrottleLimit -eq 1 -or -not $IsWindows)) { Write-UiNote '  [note] -ChildTimeoutMinutes applies to separate windows only (Windows, -ThrottleLimit given above 1).' }
        if ($Mode -eq 'Deploy' -and $throttleBound -and $ThrottleLimit -ne 1 -and -not $IsWindows) { Write-UiNote '  [note] -ThrottleLimit above 1 needs Windows (separate windows); on this platform the children run one after the other.' }
        if ($OvfToolPrompts -and $limitCounts -and $ThrottleLimit -ne 1) { Write-UiNote '  [note] -OvfToolPrompts needs the serial run: ovftool asks in this console.' }
        if ($Mode -eq 'Cycle' -and $ContinueOnError) {
            # The cycle meaning of the Import switch.
            if ($Apply) { Write-UiNote '  [note] -ContinueOnError: Cycle: the next block runs after a block with a failed row; the import inside a cycle row is unchanged' }
            else { Write-UiNote '  [note] -ContinueOnError applies with -Apply: the next block runs after a block with a failed row; the import inside a cycle row is unchanged' }
        }
        if ($AllowPasswordInTarget) { Write-UiNote '  [note] -AllowPasswordInTarget: a vCenter password inside an INI is accepted with a warning; it stays a secret at rest in a plain file.' }
        if ($SkipCertificateCheck) { Write-UiNote '  [note] -SkipCertificateCheck: TLS validation is off for the calls to the appliances; a fresh appliance presents a self-signed admin certificate, so the verification needs it until the certificate is replaced. The vCenter calls follow -VerifyVCenterCertificate.' }
        # 0.10.0: the values of the
        # placement and of Workspace ONE Intelligence, checked before any row
        # is read. A path is resolved from the current location here, once.
        if ($OvaPath) { $OvaPath = Resolve-UagOvaPath -Value $OvaPath }
        if ($VCenter) {
            # Judged a second time for a value restored from the manifest of a resumed run.
            $vcAddr = Resolve-UagVCenterAddress -Text $VCenter
            if (-not $vcAddr.Ok) { throw "$($vcAddr.Problem)." }
            $VCenter = [string]$vcAddr.Address
        }
        # A table taken back from the manifest names the manifest when a file
        # moved (0.10.1): the administrator typed no
        # -IntelligenceCredentials on this resume.
        try { $intelFiles = Resolve-UagIntelligenceCredentials -Table $IntelligenceCredentials }
        catch {
            if (-not $intelRestored) { throw }
            throw "the Workspace ONE Intelligence credentials files recorded in the manifest of the run being resumed ($(Join-Path $runDir 'manifest.json')) cannot be used: $($_.Exception.Message). Put the file back where the run found it, or pass -IntelligenceCredentials (or -NoIntelligence) on this resume."
        }
        $DatacenterFolder = ([string]$DatacenterFolder).Trim().Trim('/')
        if ($NoPlacementDiscovery) {
            foreach ($sw in @(@{ N = '-VCenter'; V = [bool]$VCenter }, @{ N = '-DatacenterFolder'; V = $datacenterFolderGiven })) { if ($sw.V) { Write-UiNote "  [ignored] $($sw.N): -NoPlacementDiscovery reads no placement from vCenter." } }
        } elseif ($NoVCenterCheck) {
            foreach ($sw in @(@{ N = '-VCenter'; V = [bool]$VCenter }, @{ N = '-DatacenterFolder'; V = $datacenterFolderGiven })) { if ($sw.V) { Write-UiNote "  [ignored] $($sw.N): -NoVCenterCheck makes no vCenter call, so no placement is discovered." } }
        }
        if ($NoIntelligence) { Write-UiNote '  [note] -NoIntelligence: a Workspace ONE Intelligence section whose credentials file is missing is left out of the prepared INI; configure it in the Admin UI after the deployment.' }
        if ($NoIntelligence -and $intelFiles.Count -gt 0) { Write-UiNote "  [note] -NoIntelligence with -IntelligenceCredentials: the table wins for the names it holds ($(@($intelFiles.Keys) -join ', ')); -NoIntelligence leaves out the sections of every other name." }
        if ($VerifyVCenterCertificate) { Write-UiNote '  [note] -VerifyVCenterCertificate: the script''s vCenter calls accept a trusted certificate only, and uagdeploy.ps1 is started without -noSSLVerify, so OVF Tool checks the certificate too.' }
    }
    if ($ExpectRelease -and $ExpectRelease -notmatch '^\d{2}\.\d{2}(\.\d+)?$') { throw "-ExpectRelease '$ExpectRelease' is not YY.MM or YY.MM.P (26.09, or 26.09.1 to require the patch level too)." }
    if ($Mode -ne 'Import') {
        foreach ($sw in @(@{ N = '-FromRun'; V = [bool]$FromRun }, @{ N = '-JsonFolder'; V = [bool]$JsonFolder }, @{ N = '-TestConnection'; V = [bool]$TestConnection },
                          @{ N = '-AllowNewest'; V = [bool]$AllowNewest }, @{ N = '-ClearQuiesceMode'; V = [bool]$ClearQuiesceMode },
                          @{ N = '-AllowCrossAppliance'; V = [bool]$AllowCrossAppliance })) {
            if ($sw.V) { Write-UiNote "  [ignored] $($sw.N): an Import switch$(if ($Mode -eq 'Cycle') { ' (the cycle imports cross-appliance and keeps the INI''s quiesceMode by design)' })." }
        }
        if ($ContinueOnError -and $Mode -ne 'Cycle') { Write-UiNote '  [ignored] -ContinueOnError: an Import or Cycle switch.' }
        $importOf = if ($Mode -eq 'Cycle' -and -not $ImportAfterDeploy) { 'applies to the import of -ImportAfterDeploy' } elseif ($Mode -ne 'Cycle') { 'an Import switch' } else { '' }
        if ($importOf) {
            foreach ($sw in @(@{ N = '-AllowAdminSamlChange'; V = [bool]$AllowAdminSamlChange }, @{ N = '-NoSideObjects'; V = [bool]$NoSideObjects })) {
                if ($sw.V) { Write-UiNote "  [ignored] $($sw.N): $importOf." }
            }
            foreach ($pn in 'SettleTimeoutMinutes', 'SettleStableCount', 'SettlePollSeconds') { if ($PSBoundParameters.ContainsKey($pn)) { Write-UiNote "  [ignored] -${pn}: $importOf." } }
        }
    } else {
        if ($FromRun -and $JsonFolder) { throw '-FromRun and -JsonFolder exclude each other: one source per run.' }
        if (-not $FromRun -and -not $JsonFolder) { throw 'Import needs a source: -FromRun <run folder of an earlier Export or Import> or -JsonFolder <folder holding <Name>.json files>.' }
        if ($TestConnection -and $Apply) { Write-UiNote '  [ignored] -TestConnection: a dry-run switch; -Apply reads every appliance anyway.' }
        if ($ContinueOnError -and -not $Apply) { Write-UiNote '  [ignored] -ContinueOnError: nothing is applied without -Apply.' }
        if ($Force -and -not $Apply) { Write-UiNote '  [ignored] -Force: nothing is applied without -Apply.' }
        if ($ClearQuiesceMode -and -not $Apply) { Write-UiNote '  [note] -ClearQuiesceMode applies only with -Apply.' }
        if ($AllowCrossAppliance -and -not $Apply -and -not $TestConnection) { Write-UiNote '  [note] -AllowCrossAppliance applies with -Apply (and to the -TestConnection preview).' }
        if ($Apply -and $SettleTimeoutMinutes -eq 0) { Write-UiNote '  [note] -SettleTimeoutMinutes 0: no settle poll; the next appliance starts while this one may still be restarting services.' }
        if ($NoSideObjects) { Write-UiNote '  [note] -NoSideObjects: the aggregate only; the ssh keys and the auth-method objects are not imported.' }
        if ($Redact -or $AdminUIINI) { Write-UiNote '  [ignored] -Redact and -AdminUIINI: the pre-change backup is always complete and deployable.' }
    }
    if ($Mode -ne 'Cycle') {
        foreach ($sw in @(@{ N = '-ImportAfterDeploy'; V = [bool]$ImportAfterDeploy }, @{ N = '-ManualCutover'; V = [bool]$ManualCutover }, @{ N = '-RetireOld'; V = [bool]$RetireOld }, @{ N = '-InPlace'; V = [bool]$InPlace })) {
            if ($sw.V) { Write-UiNote "  [ignored] $($sw.N): a Cycle switch." }
        }
        foreach ($pn in 'CutoverWaitSeconds', 'ShutdownWaitSeconds', 'DrainSeconds', 'TailOrder', 'OldVmSuffix') {
            # 0.11.2: -CutoverWaitSeconds is also the window of a Deploy's way into service.
            if ($pn -eq 'CutoverWaitSeconds' -and $Mode -eq 'Deploy') { continue }
            if ($PSBoundParameters.ContainsKey($pn)) { Write-UiNote "  [ignored] -${pn}: a Cycle switch." }
        }
        if ($ForcePowerOff) { Write-UiNote '  [ignored] -ForcePowerOff: a Cycle switch (with -InPlace).' }
        # -RenameOld is refused outside Cycle in place: a rename
        # asked for and silently left out would leave a same-named VM in the
        # way of OVF Tool.
        if ($RenameOld) { throw "-RenameOld belongs to -Mode Cycle with -InPlace (the old VM is renamed before its shutdown); it cannot be used with -Mode $Mode." }
    } else {
        if ($InPlace -and $NoVCenterCheck) { throw '-InPlace needs the vCenter API for the shutdown of the old appliance; it cannot be combined with -NoVCenterCheck.' }
        if ($RenameOld -and -not $InPlace) { throw '-RenameOld needs -InPlace: the old VM is renamed before its shutdown, so the new VM may take its name. Side by side both VMs run, each under its own name.' }
        if ($RenameOld -and $AllowOverwrite) { throw '-RenameOld and -AllowOverwrite exclude each other: -RenameOld keeps the old VM under a suffixed name, -AllowOverwrite lets ovftool delete it.' }
        if ($RenameOld) {
            $suffixProblem = Test-UagOldVmSuffix -Suffix $OldVmSuffix
            if ($suffixProblem) { throw "-OldVmSuffix '$OldVmSuffix' cannot be used: $suffixProblem." }
        } elseif ($PSBoundParameters.ContainsKey('OldVmSuffix')) { Write-UiNote '  [ignored] -OldVmSuffix: applies with -RenameOld.' }
        if ($ForcePowerOff -and -not $InPlace) { Write-UiNote '  [ignored] -ForcePowerOff: applies with -InPlace (the shutdown of the old appliance).' }
        if ($InPlace -and $ManualCutover) { Write-UiNote '  [ignored] -ManualCutover: -InPlace has no cut-over (the old appliance is shut down; the new one is put into service).'; $ManualCutover = [switch]$false }
        if (-not $InPlace) { foreach ($pn in 'ShutdownWaitSeconds', 'DrainSeconds') { if ($PSBoundParameters.ContainsKey($pn)) { Write-UiNote "  [ignored] -${pn}: applies with -InPlace." } } }
        if ($ManualCutover -and $PSBoundParameters.ContainsKey('CutoverWaitSeconds')) { Write-UiNote '  [ignored] -CutoverWaitSeconds: -ManualCutover moves no traffic.' }
        if (-not $ImportAfterDeploy) { Write-UiNote '  [note] without -ImportAfterDeploy the new appliance keeps the configuration of its INI only; the export of the old appliance is the record and the rollback.' }
        else { Write-UiNote '  [note] -ImportAfterDeploy: after its deployment each new appliance takes the configuration of the appliance it replaces, so the import sets a setting of the INI back to the old value (kept for the new appliance: the network block, uagName, quiesceMode, the host header list, a Kerberos realm it already holds). Each row lists the settings its INI sets differently right after its export, before anything is shut down.' }
        if ($ManualCutover -and $RetireOld) { Write-UiNote '  [note] -RetireOld with -ManualCutover: the checklist assumes the operator quiesced the old appliance.' }
    }
    if ($Mode -eq 'Export' -and $AdminUIINI) { Write-UiNote '  [note] -AdminUIINI: the deployable INI is replaced by the Admin UI form; the appliance''s own export is saved as well.' }
    # 0.11.2: whether a Deploy puts its appliances into service after their verification, and
    # the in-service expectation of a Verify.
    if ($IntoService -and $StayQuiesced) { throw '-IntoService and -StayQuiesced exclude each other: the first puts each new appliance into service after its verification, the second leaves it quiesced.' }
    if ($Mode -ne 'Deploy') {
        if ($IntoService) { Write-UiNote "  [ignored] -IntoService: a Deploy switch$(if ($Mode -eq 'Cycle') { ' (a cycle puts its new appliances into service by itself, unless -ManualCutover)' })." }
        if ($StayQuiesced) { Write-UiNote "  [ignored] -StayQuiesced: a Deploy switch$(if ($Mode -eq 'Cycle') { ' (-ManualCutover leaves the appliances of a cycle as they are)' })." }
    }
    # 0.11.6: the window of a Deploy is the one of its way into service, which
    # -StayQuiesced leaves out. With neither switch a yes at the one question of an apply
    # still uses the window; the plan says when no question will be asked.
    if ($Mode -eq 'Deploy' -and $StayQuiesced -and $PSBoundParameters.ContainsKey('CutoverWaitSeconds')) { Write-UiNote '  [ignored] -CutoverWaitSeconds: -StayQuiesced puts no appliance into service.' }
    if ($InService) {
        if ($Mode -eq 'Verify') { Write-UiNote '  [note] -InService: every appliance is expected in service (quiesceMode false, 200 on its health URL), whatever its INI says.' }
        else { Write-UiNote '  [ignored] -InService: a Verify switch.' }
    }
    if ($Mode -eq 'Deploy') {
        # Deploy verifies each new appliance with the admin password the deploy
        # sets (0.10.1: the note said -Credential won).
        $credGiven = @(@(@{ N = '-Credential'; V = [bool]$Credential }, @{ N = '-SecretName'; V = [bool]$SecretName }) | Where-Object { $_.V } | ForEach-Object { $_.N })
        if ($credGiven.Count -gt 0) { Write-UiNote "  [ignored] $($credGiven -join ', '): Deploy verifies with the admin password of the deploy." }
    } elseif ($Credential -and $SecretName) { Write-UiNote '  [ignored] -SecretName: -Credential was given and wins.' }
    if ($SkipCertificateCheck -and $Mode -notin @('Deploy', 'Cycle')) { Write-UiNote '  [note] -SkipCertificateCheck: TLS validation is off for this run; the credential can reach an impostor.' }
    if ($Redact -and $Mode -eq 'Export') { Write-UiNote '  [note] -Redact: the JSON files of this run cannot be imported.' }
    # The IdP metadata repair offer (UAG-14582, section F2): the switch is the
    # consent of the run, given on the command line or taken back from the
    # manifest of the run being resumed. Verify changes nothing and ignores it.
    $script:UagIdpRepair['Switch'] = ([bool]$RepairIdpMetadata -and $Mode -ne 'Verify')
    if ($RepairIdpMetadata) {
        if ($Mode -eq 'Verify') { Write-UiNote '  [ignored] -RepairIdpMetadata: an Export, Import, Deploy or Cycle switch.' }
        elseif ($Mode -eq 'Export' -and $NoSamlMetadata) { Write-UiNote '  [note] -RepairIdpMetadata with -NoSamlMetadata: no IdP metadata XML is saved in this run, so no re-wrapped copy can be written.' }
        else { Write-UiNote '  [note] -RepairIdpMetadata: an IdP signing certificate marked CA:TRUE is re-wrapped as CA:FALSE over the same public key, in a copy kept in the run folder (UAG-14582); the INI, the metadata file and the exported files stay as they are.' }
    } elseif ($Mode -eq 'Cycle' -and $ImportAfterDeploy -and $AllowAdminSamlChange) {
        # The export of an old appliance is not known before the apply, and nothing is
        # asked in the middle of a cycle: the dry run says what the apply will do.
        Write-UiNote '  [note] -ImportAfterDeploy with -AllowAdminSamlChange and no -RepairIdpMetadata: a row whose export has admin SAML on with an IdP signing certificate marked CA:TRUE, while its INI leaves admin SAML off and the OVA is 26.06 to 26.09.0, is refused right after its export, before any rename or shutdown (UAG-14582). Nothing is asked in the middle of a cycle; -RepairIdpMetadata is the consent.'
    }

    # ---- Deploy: the package, before any row is read ----------------------------
    $pkg = $null
    if ($Mode -in @('Deploy', 'Cycle')) {
        if ([string]::IsNullOrWhiteSpace($UagDeployScript)) {
            if (-not $guideOk) { throw 'No deployment script: pass -UagDeployScript <path to uagdeploy.ps1>.' }
            $UagDeployScript = Read-UagGuidedDeployScript
        }
        $pkg = Resolve-UagDeployPackage -UagDeployScript $UagDeployScript -OvfToolPath $OvfToolPath -VerifyOva:$VerifyOva -VerifyVCenterCertificate:$VerifyVCenterCertificate
        # The certificate default, said once per run. When the
        # uagdeploy.ps1 in use has no -noSSLVerify, OVF Tool still verifies:
        # the note then speaks of the script's own calls only, and the note
        # of the package follows.
        if ($script:VcSkipCert) {
            if ($pkg.NoSslVerify) { Write-UiNote "  [note] $($script:UagVcCertNote)" }
            else { Write-UiNote '  [note] vCenter certificate not verified (the default): the script''s vCenter calls accept any certificate. -VerifyVCenterCertificate verifies them.' }
        }
        foreach ($n in $pkg.Notes) { Write-UiNote "  [note] $n" }
        Write-UiText "  Deployment package: $($pkg.Dir) (the children run there; relative paths in the INIs resolve from it)"
    }

    # ---- Workbook --------------------------------------------------------------
    Write-UiRunSection -Title 'Workbook' -Lazy
    if ([string]::IsNullOrWhiteSpace($Workbook)) {
        if (-not $guideOk) { throw 'No workbook: pass -Workbook <file>.' }
        $Workbook = Read-UagGuidedWorkbook
    }
    if (-not (Test-Path -LiteralPath $Workbook -PathType Leaf)) { throw "Workbook not found: $Workbook" }
    $Workbook = (Resolve-Path -LiteralPath $Workbook).ProviderPath
    if ($resuming) {
        # 0.10.1: the rows of a resumed run come from the
        # workbook of the run. Another path holding the same content (a
        # workbook moved or copied) is accepted with a note; another workbook
        # is refused before anything is done. A changed content under the
        # run's own path stays a note: the states of the run decide.
        $hashNow = Get-UagFileHash -Path $Workbook
        $was = [string]$manifest.workbook.path
        $sameCase = if ($IsWindows -or $IsMacOS) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
        $wasFull = $was
        try { if ($was) { $wasFull = [IO.Path]::GetFullPath($was) } } catch { $wasFull = $was }
        if ($PSBoundParameters.ContainsKey('Workbook') -and $was -and -not [string]::Equals($wasFull, $Workbook, $sameCase)) {
            if ($hashNow -eq [string]$manifest.workbook.sha256) { Write-UiNote "  [note] -Workbook: another path with the content of the run's workbook (moved or copied); the run started with $was." }
            else { throw "-Workbook $Workbook is not the workbook of the run being resumed ($was), and its content differs. A resume reads the rows of its own workbook: leave -Workbook out, or start a new run. Nothing was done." }
        } elseif ($hashNow -ne [string]$manifest.workbook.sha256) {
            Write-UiNote '  [note] the workbook changed since the run started; rows are re-read from the current file, states from the run.'
        }
        # 0.11.6: the sheet of the run comes back with its other parameters. Another
        # sheet given on the resume is refused before anything is done, as another workbook is: its rows are not the rows of the run. Sheet names compare without
        # regard to letter case, as Excel names them; a .csv has no sheet, and a run folder
        # written before 0.11.6 records none, so nothing is compared there (the rows the run
        # never had are left out below all the same).
        $wasSheet = if ($mp.PSObject.Properties['WorksheetName']) { [string]$mp.WorksheetName } else { '' }
        if ($PSBoundParameters.ContainsKey('WorksheetName') -and $wasSheet -and $wasSheet -ine [string]$WorksheetName -and [IO.Path]::GetExtension($Workbook) -ine '.csv') {
            throw "-WorksheetName '$WorksheetName' is not the sheet of the run being resumed ('$wasSheet'). A resume reads the rows of its own sheet: leave -WorksheetName out, or start a new run. Nothing was done."
        }
    }
    # A .csv has no sheets (0.10.1).
    if ($PSBoundParameters.ContainsKey('WorksheetName') -and [IO.Path]::GetExtension($Workbook) -ieq '.csv') { Write-UiNote '  [ignored] -WorksheetName: a .csv workbook has no sheets.' }
    $unknownCols = @(Test-UagWorkbookColumns -Path $Workbook -WorksheetName $WorksheetName)
    if ($unknownCols.Count -gt 0) { Write-UiNote "  [note] columns ignored: $($unknownCols -join ', ')" }
    # 0.10.8: a column headed '[Section] key' sets this key in the prepared INI of each row whose
    # cell is filled. Deploy and Cycle apply it, Verify reads the INI with it; the other modes
    # read no INI.
    $overrideCols = @(Get-UagWorkbookOverrideColumns -Path $Workbook -WorksheetName $WorksheetName)
    if ($overrideCols.Count -gt 0) {
        if ($Mode -in @('Deploy', 'Cycle', 'Verify')) { Write-UiNote "  [note] override columns: $($overrideCols -join ', ') (a filled cell sets this key for its row; the INI itself is not written)" }
        else { Write-UiNote "  [note] override columns not read by -Mode ${Mode}: $($overrideCols -join ', ')" }
    }
    $allRows = @(Import-UagWorkbook -Path $Workbook -WorksheetName $WorksheetName)
    if ($allRows.Count -eq 0) {
        # Nothing selected, as with every row disabled (0.10.1): exit code 2.
        Write-UiNote "  No row with an Fqdn in '$Workbook'$(if ([IO.Path]::GetExtension($Workbook) -ine '.csv') { " (sheet '$WorksheetName')" }). Nothing to do."
        Write-AuditEntry -Outcome NOTHING -Stage 'selection' -Rows 0
        exit 2
    }
    $sel = Select-UagRows -Rows $allRows -Only $Only -Environment $Environment
    # A run started with -Pick recorded the Names of its rows as
    # -Only; its resume selects them by Name alone, so no row sharing the INI of a picked row (or
    # matching an entry by its Fqdn) joins it.
    $runPicked = [bool]($resuming -and $null -ne $mp -and $mp.PSObject.Properties['OnlyPicked'] -and [bool]$mp.OnlyPicked)
    if ($runPicked -and $resumedOnly) { $sel.Selected = @(Select-UagPickedRows -Rows @($sel.Selected) -Names @($Only)) }
    if ($resuming) {
        # 0.10.1: a resume continues the rows its run
        # started with. -Only given on the resume names rows of the run (by
        # Name or Fqdn, or by the IniFile of a workbook row of the run), and
        # a row keeps the Fqdn its state file was written for: another Fqdn
        # would apply the run's states to another appliance.
        $resumeErrors = [System.Collections.Generic.List[string]]::new()
        $runRows = @{}
        foreach ($a in @(Get-UagProp $manifest 'appliances')) { if ($null -ne $a -and [string](Get-UagProp $a 'name')) { $runRows[([string]$a.name).ToLowerInvariant()] = $a } }
        # 0.11.6: a name the run holds a state file for is a row of the run too (see below).
        $hasStateFile = { param([string]$n) if (-not $n) { return $false }; try { return [bool](Test-Path -LiteralPath (Get-UagStatePath -RunDir $runDir -Name $n) -PathType Leaf) } catch { return $false } }
        # 0.11.6: in Import mode a row with no export file in the
        # source of the run stays selected. Its run reported it as SKIPPED and wrote neither a
        # manifest entry nor a state file for it (a run folder of 0.11.5 alike), nothing is
        # ever sent to it, and the resume reports it again as a fresh run does (the SKIPPED
        # table, the results row import/noJson). Left out is only a row which HAS a file in
        # the source and no record in the run: it would be imported. A source which cannot be
        # read keeps the rule as it was (the row is left out; the source check below stops).
        # A blank Environment cell is read as Default here, as the row loop below reads it for
        # the lookup of each row: the token of an empty cell is an error, and the row with no
        # file was left out for it.
        # Only a row which passes the row checks of the loop below (an Fqdn, a Port, a Name and
        # an Environment usable in a file name, the row contract) can have been reported by its
        # run, which stops on a validation error before any report. A row which fails one is left
        # out with the note of the rule: a row the run cannot have reported adds no error of
        # these checks to a resume. An Enabled cell with
        # no known value is not one of them: Select-UagRows raises it for every row of the
        # workbook, so it stops a resume as in 0.11.5.
        $noSourceFile = {
            param($row)
            if ($Mode -ne 'Import') { return $false }
            try {
                if (-not [string]$row.Fqdn) { return $false }
                $null = Resolve-UagPort -Text ([string]$row.Port)
                if (@(Test-UagRowContract -Row $row).Count -gt 0) { return $false }
                $envOf = if ([string]::IsNullOrWhiteSpace([string]$row.Environment)) { 'Default' } else { [string]$row.Environment }
                $safeName = ConvertTo-UagFileToken -Value ([string]$row.Name)
                $safeEnv = ConvertTo-UagFileToken -Value $envOf
                if ($FromRun) { return ($null -eq (Get-UagRunExportFiles -RunDir (Resolve-Path -LiteralPath $FromRun -ErrorAction Stop).ProviderPath -Name ([string]$row.Name))) }
                if ($JsonFolder) { return ($null -eq (Find-UagJsonFile -Folder (Resolve-Path -LiteralPath $JsonFolder -ErrorAction Stop).ProviderPath -SafeName $safeName -SafeEnv $safeEnv)) }
            } catch { return $false }
            return $false
        }
        if ($PSBoundParameters.ContainsKey('Only') -and $runRows.Count -gt 0) {
            # The selection the run started with, as its manifest records it.
            $runOnly = @(@(Get-UagProp $mp 'Only') | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
            $runEnv = @(@(Get-UagProp $mp 'Environment') | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
            $runFqdns = @($runRows.Values | ForEach-Object { [string](Get-UagProp $_ 'fqdn') } | Where-Object { $_ })
            $runIni = @($allRows | Where-Object { [string]$_.Name -and $runRows.ContainsKey(([string]$_.Name).ToLowerInvariant()) -and [string]$_.IniFile } | ForEach-Object { [string]$_.IniFile; [IO.Path]::GetFileNameWithoutExtension([string]$_.IniFile) })
            foreach ($o in @($Only | ForEach-Object { "$_".Trim() } | Where-Object { $_ })) {
                if ($runRows.ContainsKey($o.ToLowerInvariant()) -or $o -in $runFqdns -or $o -in $runIni -or (& $hasStateFile $o)) { continue }
                # The selection of the run can be typed again. A row the run reported as SKIPPED for
                # want of an export file is named as the selection names a row (Name, Fqdn, IniFile
                # or its stem) and is no error here; the rule below keeps it, and the row loop
                # reports it again. Only a row the selection of the run selects, by its -Only and
                # -Environment as the manifest records them (none on record: every row), so a row
                # with no file which the run never selected stays no row of the run.
                $namesNoFileRow = $false
                foreach ($w in $allRows) {
                    $stem = if ([string]$w.IniFile) { [IO.Path]::GetFileNameWithoutExtension([string]$w.IniFile) } else { '' }
                    if (($o -eq $w.Name -or $o -eq $w.Fqdn -or $o -eq $w.IniFile -or ($stem -and $o -eq $stem)) -and [string]$w.Name -and (& $noSourceFile $w) -and
                        @(& { $q = @((Select-UagRows -Rows @($w) -Only $runOnly -Environment $runEnv -Quiet).Selected); if ($runPicked) { Select-UagPickedRows -Rows $q -Names $runOnly } else { $q } }).Count -gt 0) { $namesNoFileRow = $true; break }
                }
                if ($namesNoFileRow) { continue }
                $resumeErrors.Add("-Only ${o}: names no row of the run being resumed (its rows: $(@($runRows.Values | ForEach-Object { [string]$_.name }) -join ', ')). A resume continues the rows its run started with; start a new run for another row.")
            }
        }
        # 0.11.6: a resume continues the rows of its own run and no other. A
        # selected row the manifest does not list, and the run holds no state file for, is left
        # out with one note before any state file is written for it, whatever selected it: a
        # blank Environment cell read as Default, a row added to the workbook, another sheet of a
        # run folder written before 0.11.6. A row with a state file and no manifest entry (one a
        # resume before 0.11.6 took in) stays: the run has records of it. A new run takes the rest.
        if ($runRows.Count -gt 0) {
            $ofRun = {
                param($row)
                $n0 = [string]$row.Name
                if (-not $n0) { return $false }
                return ($runRows.ContainsKey($n0.ToLowerInvariant()) -or (& $hasStateFile $n0) -or (& $noSourceFile $row))
            }
            $notOfRun = @($sel.Selected | Where-Object { -not (& $ofRun $_) })
            if ($notOfRun.Count -gt 0) {
                $sel.Selected = @($sel.Selected | Where-Object { & $ofRun $_ })
                $outLabels = @($notOfRun | ForEach-Object { "row $($_.Line) [$(if ($_.Name) { $_.Name } elseif ($_.IniFile) { $_.IniFile } else { $_.Fqdn })]" })
                $runNames = @(@(Get-UagProp $manifest 'appliances') | ForEach-Object { [string](Get-UagProp $_ 'name') } | Where-Object { $_ })
                $one = ($notOfRun.Count -eq 1)
                Write-UiNote "  [note] $($outLabels -join ', ') $(if ($one) { 'is' } else { 'are' }) not part of the run being resumed and $(if ($one) { 'is' } else { 'are' }) left out: a resume continues the rows its run started with ($($runNames -join ', ')). Start a new run for $(if ($one) { 'it' } else { 'them' })."
            }
        }
        foreach ($r in @($sel.Selected)) {
            if (-not [string]$r.Name -or -not [string]$r.Fqdn) { continue }
            $st0 = $null
            try { $st0 = Get-UagState -RunDir $runDir -Name $r.Name } catch { $st0 = $null }
            $was = if ($st0) { [string](Get-UagProp $st0 'fqdn') } else { '' }
            if ($was -and $was -ne [string]$r.Fqdn) {
                $resumeErrors.Add("row $($r.Line) [$($r.Name)]: Fqdn $($r.Fqdn) is not the appliance of this row in the run being resumed ($was); its state file belongs to $was. Put the Fqdn back in the workbook, or start a new run.")
            }
        }
        if ($resumeErrors.Count -gt 0) {
            Write-UiWarn '  Validation failed:'
            foreach ($e in $resumeErrors) { Write-ErrorEntry -Message "  $e" -Stage 'validation' }
            throw "$($resumeErrors.Count) validation error(s) against the run being resumed. Nothing was done."
        }
    }
    # 0.11.8: -Pick, the picker over the rows the workbook, -Environment and the Enabled column
    # selected (a resume: the rows of its run). The rows picked
    # ARE the selection, never widened by the filter of -Only (which also matches an Fqdn, an
    # IniFile and its name, so a row sharing the INI of a picked row came in). Their Names are
    # -Only in the manifest of a new run, with OnlyPicked, and a resume reads them back by Name
    # alone (Select-UagPickedRows). Nothing picked is nothing selected: exit code 2.
    $onlyPicked = $false
    # 0.11.9: the rows chosen at the rows question of the walk are the selection too, through the
    # path of -Pick: -Only (their names) selected them and perhaps a row sharing the INI of one of
    # them; the rows of the lines chosen alone stay.
    if ($fullWalk -and $null -ne $walk -and @($walk.PickedLines).Count -gt 0 -and @($sel.Errors).Count -eq 0) {
        $sel.Selected = @($sel.Selected | Where-Object { [int]$_.Line -in @($walk.PickedLines) })
        $onlyPicked = $true
    }
    if ($Pick -and @($sel.Errors).Count -eq 0) {
        $picked = @(Invoke-UagRowPicker -Rows @($sel.Selected))
        if ($picked.Count -eq 0) {
            Write-UiNote '  -Pick: no row picked. Nothing to do.'
            Write-AuditEntry -Outcome NOTHING -Stage 'selection' -Rows 0 -Detail 'nothing picked'
            exit 2
        }
        $Only = [string[]]@($picked | ForEach-Object { if ([string]$_.Name) { [string]$_.Name } elseif ([string]$_.Fqdn) { [string]$_.Fqdn } else { [string]$_.IniFile } })
        $sel.Selected = @($picked)
        $onlyPicked = -not $resuming
        Write-UiText "  -Pick: $($sel.Selected.Count) row(s) picked: $($Only -join ', ')"
    }
    $errors = [System.Collections.Generic.List[string]]::new()
    foreach ($e in $sel.Errors) { $errors.Add($e) }
    $plan = [System.Collections.Generic.List[object]]::new()
    $noJson = [System.Collections.Generic.List[object]]::new()
    $seen = @{}
    $deployPlans = @{}
    $launchedNames = @{}   # 0.11.6: the Name of a row -> the VM name the run being resumed launched for it
    $iniRoot = if ($IniFolder -and $Mode -in @('Verify', 'Deploy', 'Cycle')) { (Resolve-Path -LiteralPath $IniFolder).ProviderPath } else { Split-Path -Parent (Resolve-Path -LiteralPath $Workbook).ProviderPath }
    # 0.11.0: where each row takes its INI from. A kept INI (IniFile), else the export of the row
    # CloneFrom names, else the export of the row itself: its baseline, else the newest export of a
    # run folder (Resolve-UagRowSource). Every row of the workbook is resolved, not the selection
    # alone: the checks reading every enabled row (two rows on one name or one address) read the
    # same INI. No appliance is signed in to for this: files are read.
    $baselineRoot = ''
    if ($Mode -in @('Export', 'Deploy', 'Cycle')) { $baselineRoot = Resolve-UagBaselineRoot -BaselineFolder $BaselineFolder -Workbook $Workbook }
    if ($Mode -in @('Deploy', 'Cycle')) {
        $allRowNames = @($allRows | ForEach-Object { [string]$_.Name } | Where-Object { $_ })
        # 0.11.6: a resume reads only the run folders before its own, the ones its dry run could
        # read, so a cycle never takes its own export as the source of a row.
        $beforeRun = if ($resuming -and $runDir) { Split-Path -Leaf $runDir } else { '' }
        # 0.11.6: the folder itself goes with its name, so a run folder
        # is before the run by the start its manifest records, whatever the two folders are named.
        $beforeRunDir = if ($beforeRun) { [string]$runDir } else { '' }
        foreach ($r0 in $allRows) {
            $src0 = Resolve-UagRowSource -Row $r0 -IniRoot $iniRoot -BaselineRoot $baselineRoot -OutputRoot $OutputRoot -RowNames $allRowNames -BeforeRun $beforeRun -BeforeRunDir $beforeRunDir
            # On a resume, a row whose source is a
            # file no longer found (its kept INI, or the export its dry run read, deleted since) deploys the
            # INI its run prepared, as step 1 of the preparation reuses it, when the run folder holds exactly
            # one; one note says so. With none, or several, the error of the source stands.
            if ($beforeRun -and [string]$src0.Kind -eq 'none' -and [string](Get-UagProp $src0 'Missing') -and [string]$r0.Name) {
                $prep0 = Find-UagRunPreparedIni -RunDir $runDir -Name ([string]$r0.Name)
                if ($prep0) {
                    $src0 = [pscustomobject]@{ Kind = 'prepared'; Path = $prep0; SourceName = [string]$src0.SourceName; Error = ''; Missing = ''
                                               Notes = @(@($src0.Notes) + "the source of $([string]$r0.Name) is no longer found ($([string]$src0.Missing)); this resume deploys the INI its run prepared: $prep0") }
                }
            }
            foreach ($kv in @{ IniPath = [string]$src0.Path; SourceKind = [string]$src0.Kind; SourceName = [string]$src0.SourceName; SourceNotes = @($src0.Notes); SourceError = [string]$src0.Error }.GetEnumerator()) {
                $r0 | Add-Member -NotePropertyName $kv.Key -NotePropertyValue $kv.Value -Force
            }
        }
    }
    $importRunDir = ''
    if ($Mode -eq 'Import') {
        if ($FromRun) {
            if (-not (Test-Path -LiteralPath $FromRun -PathType Container)) { throw "-FromRun folder not found: $FromRun" }
            $importRunDir = (Resolve-Path -LiteralPath $FromRun).ProviderPath
            $redactedRun = Get-UagRedactedRunText -RunDir $importRunDir
            if ($redactedRun) { throw $redactedRun }
        } else {
            if (-not (Test-Path -LiteralPath $JsonFolder -PathType Container)) { throw "-JsonFolder not found: $JsonFolder" }
            $JsonFolder = (Resolve-Path -LiteralPath $JsonFolder).ProviderPath
        }
    }
    # The preparation of the INIs (0.10.0): one context for every row of Deploy and Cycle. Get-UagDeployPlan
    # prepares each row before its lint: -OvaPath, the vSphere keys still
    # missing from the placement of the appliance being replaced, the
    # Workspace ONE Intelligence pointer. The vCenter credential a row needs
    # for the discovery is asked for there, once, and kept in the context
    # (VcCred) for the lookup and the launch copy. Nothing is written.
    if ($Mode -in @('Deploy', 'Cycle')) {
        $prepCtx = @{ Interactive = [bool]$guideOk; DeployDir = [string]$pkg.Dir; OvaPath = [string]$OvaPath; VCenter = [string]$VCenter; VcCred = $VCenterCredential
                      DatacenterFolder = [string]$DatacenterFolder; DatacenterFolderGiven = [bool]$datacenterFolderGiven
                      NoPlacementDiscovery = [bool]$NoPlacementDiscovery; NoVCenterCheck = [bool]$NoVCenterCheck
                      IntelligenceCredentials = $intelFiles; NoIntelligence = [bool]$NoIntelligence
                      ImportAfterDeploy = ($Mode -eq 'Cycle' -and [bool]$ImportAfterDeploy); InPlace = ($Mode -eq 'Cycle' -and [bool]$InPlace)
                      Resuming = [bool]$resuming; RunDir = [string]$runDir }
    }
    # 0.10.1: every vCenter a vCenter credential of the run
    # is sent to, named before the first login: the hosts of the INIs' target=
    # lines, and -VCenter for an INI naming none (Get-UagRunVcTargets). Only
    # host and port are printed, never a user name or a password a target= may
    # carry.
    # Per-host credentials: the rule on several vCenter
    # servers is applied here, where the list is complete and nothing has
    # logged in yet: in a dry run as in an apply, again on a resume, and in
    # Verify for check 1. With -NoVCenterCheck the script calls no vCenter,
    # but the credential still reaches the target of each INI through its
    # launch copy, unless -OvfToolPrompts leaves the password to ovftool.
    # The checks of the rows, one section: the vCenter logins they need, the
    # preparation of each INI, then the warnings, said once when several rows
    # share one (Add-RowWarning, Write-RowWarningGroups), then the errors.
    $checksTitle = if ($Mode -in @('Deploy', 'Cycle')) { 'INI checks' } elseif ($Mode -eq 'Import') { 'File checks' } else { 'Row checks' }
    Write-UiRunSection -Title $checksTitle -Lazy
    $script:UiRowWarnings = [System.Collections.Generic.List[object]]::new()
    $warningsLeftOut = [System.Collections.Generic.List[string]]::new()   # 0.10.5: rows of a resume whose INI was deployed already
    $vcSends = $false
    if ($Mode -in @('Deploy', 'Cycle')) { $vcSends = -not ($NoVCenterCheck -and $OvfToolPrompts) }
    elseif ($Mode -eq 'Verify') { $vcSends = (-not $NoVCenterCheck) -and ($VCenterCredential -or $script:UagVcCredByHost.Count -gt 0) }
    if ($vcSends) {
        $vcRun = Get-UagRunVcTargets -Rows @($sel.Selected) -IniRoot $iniRoot -VCenter $(if ($Mode -ne 'Verify' -and -not $NoVCenterCheck -and -not $NoPlacementDiscovery) { [string]$VCenter } else { '' }) `
                     -RunDir $(if ($resuming -and $Mode -ne 'Verify') { [string]$runDir } else { '' })
        $vcNamed = @($vcRun.Targets)
        if ($vcNamed.Count -gt 0) { foreach ($k0 in @(Get-UagVcUnusedKeys -Targets $vcNamed)) { Write-UiNote "  [note] -VCenterCredentialByHost: '$k0' is none of the vCenter servers the selected rows name; its entry is used only when the run meets this server." } }
        Invoke-UagVcCredentialRule -Targets $vcNamed -Default $VCenterCredential -UserHints $vcRun.Users -DefaultOnly:($Mode -eq 'Verify' -or [bool]$NoVCenterCheck)
        # Verify sends nothing to a vCenter the run holds no credential for (check 1 of its rows is not run).
        if ($Mode -eq 'Verify' -and -not $VCenterCredential) { $vcNamed = @($vcNamed | Where-Object { $a0 = ConvertTo-UagVCenterAddress -Text $_; $a0 -and (Get-UagVcMappedCredential -VcHost ([string]$a0.HostName) -Port ([int]$a0.Port)) }) }
        if (-not $NoVCenterCheck -and $vcNamed.Count -gt 0) { Write-UagVCenterHostList -Targets @($vcNamed) -UserName $(if ($VCenterCredential) { [string]$VCenterCredential.UserName } else { '' }) }
    }
    foreach ($r in $sel.Selected) {
        $label = if ($r.Name) { $r.Name } else { $r.Fqdn }
        if (-not $r.Fqdn) { $errors.Add("row $($r.Line) [$label]: Fqdn is blank"); continue }
        if (-not $r.Name) { $errors.Add("row $($r.Line) [$($r.Fqdn)]: Name is blank"); continue }
        try { $r.Port = Resolve-UagPort -Text $r.Port } catch { $errors.Add("row $($r.Line) [$label]: $($_.Exception.Message)"); continue }
        try { $null = ConvertTo-UagFileToken -Value $r.Name } catch { $errors.Add("row $($r.Line) [$label]: Name: $($_.Exception.Message)"); continue }
        if (-not $r.Environment) { $r.Environment = 'Default' }
        try { $null = ConvertTo-UagFileToken -Value $r.Environment } catch { $errors.Add("row $($r.Line) [$label]: Environment: $($_.Exception.Message)"); continue }
        foreach ($ce in (Test-UagRowContract -Row $r)) { $errors.Add($ce) }
        if ($Mode -eq 'Verify') {
            $r | Add-Member -NotePropertyName IniPath -NotePropertyValue '' -Force
            # 0.10.8: the INI as the row would deploy it, the NewName column and the override
            # columns applied in memory (Get-UagRowIni), parsed here so no worker needs the
            # functions. $null leaves the worker to the file, as before (an INI the reader
            # fails on is reported by the row itself).
            $r | Add-Member -NotePropertyName IniEffective -NotePropertyValue $null -Force
            if ($r.IniFile) {
                $p = Resolve-UagIniPath -IniFile $r.IniFile -IniRoot $iniRoot
                if (-not $p) { $errors.Add("row $($r.Line) [$label]: IniFile not found: $(if ([IO.Path]::IsPathRooted($r.IniFile)) { $r.IniFile } else { Join-Path $iniRoot $r.IniFile })"); continue }
                $r.IniPath = $p
                try { $r.IniEffective = Get-UagRowIni -Row $r -IniPath $p } catch { $r.IniEffective = $null }
            }
        }
        if ($Mode -in @('Deploy', 'Cycle')) {
            # 0.11.0: the INI of the row as resolved above: its kept INI, or the export it deploys
            # from (a blank IniFile was an error until 0.10.8). The notes say which export.
            foreach ($sn in @($r.SourceNotes)) { Add-RowWarning -Row ([string]$label) -Prefix "row $($r.Line) [$label]: " -Note -Message ([string]$sn) }
            if ([string]$r.SourceError) { $errors.Add("row $($r.Line) [$label]: $($r.SourceError)"); continue }
            $p = [string]$r.IniPath
            # 0.10.8: one INI may serve several rows (a template), each with its own VM name
            # (NewName) and its own values (the override columns). Two rows which would deploy the
            # same name or the same address are found below (Get-UagDeployConflicts), from what
            # each row would deploy. Before, an INI listed twice was refused here.
            $dp = Get-UagDeployPlan -Row $r -IniPath $p -DeployDir $pkg.Dir -PackageRelease $PackageRelease -AllowPasswordInTarget:$AllowPasswordInTarget `
                      -PrepareContext $prepCtx -VerifyVCenterCertificate:$VerifyVCenterCertificate
            # 0.11.6: a resume continues the replacement its run launched, and
            # the steps past a child find it by the VM name of the plan. A row whose plan names another VM
            # than the one launched (the NewName column, or name= of an INI with no prepared INI, changed
            # since) is refused before anything is done, as a changed Fqdn is: in place, the resume took the
            # running replacement for absent and powered the old VM on beside it. A row with no launch on
            # record, and a run folder of an earlier version naming no VM, is not judged.
            $launchedVm = $null
            if ($resuming -and $runDir) { try { $launchedVm = Get-UagLaunchedVmName -State (Get-UagState -RunDir $runDir -Name $r.Name) -RunDir $runDir -Name ([string]$r.Name) } catch { $launchedVm = $null } }
            if ($null -ne $launchedVm) {
                $launchedNames[[string]$r.Name] = [string]$launchedVm.Name
                $nameChanged = Get-UagLaunchedNameProblem -Launched $launchedVm -Plan $dp
                if ($nameChanged) { $errors.Add("row $($r.Line) [$label]: $nameChanged"); continue }
            }
            # 0.10.5: a resume repeats the warnings of an INI only while its deployment is still to
            # run. An INI whose child is done was judged when it was deployed, and its warnings
            # filled the console of every resume. Its errors are still errors.
            $iniDeployed = $false
            if ($resuming -and $runDir) {
                try { $iniDeployed = [bool](Test-UagStepOk -State (Get-UagState -RunDir $runDir -Name $r.Name) -Step 'deploy') } catch { $iniDeployed = $false }
            }
            if ($iniDeployed -and @($dp.AllWarnings).Count -gt 0) { $warningsLeftOut.Add([string]$label) }
            else {
                foreach ($w in $dp.AllWarnings) {
                    # 0.11.6: in a cycle the quiesceMode line is a note, since the cycle un-quiesces the replacement itself.
                    $cq = if ($Mode -eq 'Cycle') { ConvertTo-UagCycleQuiesceNote -Text ([string]$w) -InPlace ([bool]$InPlace) -ManualCutover ([bool]$ManualCutover) } else { '' }
                    if ($cq) { Add-RowWarning -Row ([string]$label) -Prefix "row $($r.Line) [$label]: " -Note -Message $cq }
                    else { Add-RowWarning -Row ([string]$label) -Prefix "row $($r.Line) [$label]: " -Message ([string]$w) }
                }
            }
            foreach ($e in $dp.AllErrors) { $errors.Add("row $($r.Line) [$label]: $e") }
            $deployPlans[$r.Name] = $dp
            if ($dp.AllErrors.Count -gt 0) { continue }
            if ($Mode -eq 'Cycle' -and $InPlace -and [string]$r.Fqdn) {
                # In place the replacement takes the old appliance's addresses, so
                # the row's Fqdn (the name the identity provider, the certificate
                # and the operators know) is where the new appliance is reached
                # once the shutdown freed it: the admin API wait, the browser login
                # under admin SAML, the verification and the import all use it.
                $dp.VerifyTarget = [string]$r.Fqdn
            }
            if ($Mode -eq 'Deploy') {
                # 0.10.6: an appliance whose INI turns admin SAML on
                # is signed in to and verified at the row's Fqdn, the name the identity provider
                # knows it by; the wait for its admin service stays at the INI's address, and the
                # appliance behind the name proves itself after the sign-in (Get-UagNameProof).
                $byName = Get-UagDeployNameTarget -Plan $dp -Fqdn ([string]$r.Fqdn)
                $dp | Add-Member -NotePropertyName ByName -NotePropertyValue ([bool]$byName) -Force
                if ($byName) {
                    $dp.VerifyTarget = $byName
                    Add-RowWarning -Row ([string]$label) -Prefix "row $($r.Line) [$label]: " -Note -Message "admin SAML on: the browser login and the verification use the Fqdn of the row ($byName), the name the identity provider knows the appliance by; the wait for the admin service uses the management address of the INI ($($dp.ManagementAddress)), and the appliance behind the name must report this address"
                }
            }
            if ($Mode -eq 'Cycle' -and -not $InPlace) {
                # The replacement must be another appliance: its management
                # address is where the new appliance is verified while the old
                # one (Fqdn) still serves, and (0.11.6) its VM name is
                # not the name of the VM it replaces, a refusal no switch lifts.
                if ($dp.VerifyTarget -and $dp.VerifyTarget -ieq [string]$r.Fqdn) { $errors.Add("row $($r.Line) [$label]: the replacement's management address $($dp.VerifyTarget) equals the Fqdn of the appliance being replaced; the cycle keeps both up, give the replacement its own addresses"); continue }
                $nameRefusal = Get-UagSideBySideNameProblem -Row $r -Plan $dp -Launched $(if ($launchedNames.ContainsKey([string]$r.Name)) { [string]$launchedNames[[string]$r.Name] } else { '' })
                if ($nameRefusal) { $errors.Add("row $($r.Line) [$label]: $nameRefusal"); continue }
            }
        }
        if ($Mode -eq 'Import') {
            foreach ($pn in 'Json', 'Text', 'Object', 'AuthMethodFiles', 'QuiesceMode', 'AdminSaml', 'FileIdentity') { $r | Add-Member -NotePropertyName $pn -NotePropertyValue $null -Force }
            $found = $null; $amFiles = @()
            if ($importRunDir) {
                $src = Get-UagRunExportFiles -RunDir $importRunDir -Name $r.Name
                if ($src) { $found = [pscustomobject]@{ Path = $src.Json; Others = @() }; $amFiles = @($src.AuthMethods) }
            } else {
                $found = Find-UagJsonFile -Folder $JsonFolder -SafeName (ConvertTo-UagFileToken -Value $r.Name) -SafeEnv (ConvertTo-UagFileToken -Value $r.Environment)
            }
            if (-not $found) { $noJson.Add($r); continue }
            if ($found.Others.Count -gt 0) {
                $msg0 = "$($found.Others.Count + 1) files named '$($r.Name).json' under $JsonFolder (newest $($found.Path); others: $($found.Others -join '; '))"
                $msg = "row $($r.Line) [$label]: $msg0"
                if ($AllowNewest) { Add-RowWarning -Row ([string]$label) -Prefix "row $($r.Line) [$label]: " -Message "$msg0; -AllowNewest takes the newest" } else { $errors.Add("$msg. Point -JsonFolder at one run folder, or pass -AllowNewest."); continue }
            }
            $r.Json = $found.Path; $r.AuthMethodFiles = @($amFiles)
            try { $r.Text = Read-Utf8File -Path $found.Path } catch { $errors.Add("row $($r.Line) [$label]: cannot read $($found.Path): $($_.Exception.Message)"); continue }
            $chk = Test-UagSettingsStructure -Json $r.Text
            if (-not $chk.Ok) { $errors.Add("row $($r.Line) [$label]: $($found.Path) is not a settings aggregate: $($chk.Problems -join '; ')"); continue }
            $r.Object = $chk.Object
            $badFile = Get-UagImportFileProblem -Object $chk.Object -Path $found.Path -AuthMethodFiles @($amFiles)
            if ($badFile) { $errors.Add("row $($r.Line) [$label]: $badFile"); continue }
            $r.FileIdentity = Get-UagIdentity $chk.Object
            $r.QuiesceMode  = Get-UagSettingsFlag -Settings $chk.Object -Path 'systemSettings.quiesceMode'
            $r.AdminSaml    = Get-UagSettingsFlag -Settings $chk.Object -Path 'adminSAMLSettings.enable'
            if ($r.FileIdentity.UagName -and $r.FileIdentity.UagName -ne $r.Name) {
                Add-RowWarning -Row ([string]$label) -Prefix "row $($r.Line) [$label]: " -Message "the file's uagName is '$($r.FileIdentity.UagName)', the workbook Name is '$($r.Name)'; the identity match against the appliance decides"
            }
            if ($r.QuiesceMode -eq $true) {
                Add-RowWarning -Row ([string]$label) -Prefix "row $($r.Line) [$label]: " -Message "the file carries systemSettings.quiesceMode=true (exported from a quiesced appliance); importing it quiesces the target$(if ($ClearQuiesceMode) { '; -ClearQuiesceMode will set it false' } else { '. Pass -ClearQuiesceMode to import it un-quiesced' })"
            }
            # The IdP metadata repair offer (section F2): what the file carries, said before
            # any appliance is contacted; the apply (or -TestConnection) names the case.
            $idpFileNote = Get-UagImportIdpRepairFileNote -Settings $chk.Object
            if ($idpFileNote) {
                if (Get-UagIdpRepairConsentOrigin) { Add-RowWarning -Row ([string]$label) -Message ([string]$idpFileNote) -Note }
                else { Add-RowWarning -Row ([string]$label) -Prefix "row $($r.Line) [$label]: " -Message ([string]$idpFileNote) }
            }
        }
        # The file name a Name gives names its state file and its folders, so two names giving one
        # file name ('uag/1' and 'uag_1') are one row to the run: refused as a name listed twice is.
        $key = (ConvertTo-UagFileToken -Value $r.Name).ToLowerInvariant()
        if ($seen.ContainsKey($key)) {
            $first = $seen[$key]
            if ($first.Name -ieq $r.Name) { $errors.Add("row $($r.Line) [$label]: Name '$($r.Name)' is listed twice (row $($first.Line))") }
            else { $errors.Add("row $($r.Line) [$label]: Name '$($r.Name)' and Name '$($first.Name)' (row $($first.Line)) give one file name ('$key'), under which the run keeps the state and the files of a row; rename one of them") }
            continue
        }
        $seen[$key] = $r
        $plan.Add($r)
    }
    # The vCenter sessions of the preparation are logged out once the last row
    # is prepared (a refused login stays on record, so the lookup below does
    # not send it a second time); the finally at the end of the run does the
    # same when a row stopped the run before this line.
    if ($prepCtx) { Close-UagPreparationSessions -Context $prepCtx }
    # 0.11.6: the warnings of the run around the INIs (a sign-in nobody can answer, a replacement booting in service), held with those above.
    if ($Mode -in @('Deploy', 'Cycle')) { foreach ($w in @(Get-UagRunPlanWarnings -Mode $Mode -Plans @($plan | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ }) -InPlace ([bool]$InPlace) -ImportAfterDeploy ([bool]$ImportAfterDeploy) -ManualCutover ([bool]$ManualCutover) -IntoService ([bool]$IntoService) -RunDir $(if ($resuming) { [string]$runDir } else { '' }) -DrainSeconds $(if ($Mode -eq 'Cycle' -and $InPlace) { [int]$DrainSeconds } else { 0 }))) { Add-RowWarning -Row ([string]$w.Row) -Prefix ([string]$w.Prefix) -Message ([string]$w.Message) } }
    if ($Mode -in @('Deploy', 'Cycle')) { foreach ($w in @(Get-UagSelfSignedWarnings -Plans @($plan | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ }) -SkipCertificateCheck ([bool]$SkipCertificateCheck) -RunDir $(if ($resuming) { [string]$runDir } else { '' }) -IntoService ([bool]$IntoService -or $Mode -eq 'Cycle'))) { Add-RowWarning -Row $w.Row -Prefix $w.Prefix -Message $w.Message } }
    # The warnings of the rows, said once each: the ones every row holds
    # first, then the ones some rows share, then each row's own.
    $allRowNames = @($sel.Selected | ForEach-Object { if ($_.Name) { [string]$_.Name } else { [string]$_.Fqdn } } | Where-Object { $_ })
    $null = Write-RowWarningGroups -AllRows $allRowNames
    if ($warningsLeftOut.Count -gt 0) {
        Write-UiText "  The INI warnings of $($warningsLeftOut.Count) row(s) deployed earlier in this run are not repeated ($($warningsLeftOut -join ', ')): each INI was judged before its deployment."
    }
    if ($errors.Count -gt 0) {
        Write-UiBlank
        Write-UiWarn '  Validation failed:'
        foreach ($e in $errors) { Write-ErrorEntry -Message "  $e" -Stage 'validation' }
        throw "$($errors.Count) validation error(s). Nothing was done."
    }
    $enabledRows = @()
    if ($Mode -in @('Deploy', 'Cycle')) {
        # Duplicate VM names and addresses across every enabled row.
        $enabledRows = @((Select-UagRows -Rows $allRows -Quiet).Selected)
        $conf = Get-UagDeployConflicts -EnabledRows $enabledRows -IniRoot $iniRoot -Plans @($plan | ForEach-Object { $deployPlans[$_.Name] })
        if (@($conf.Warnings).Count -gt 0) { Write-UiBlank }
        foreach ($w in $conf.Warnings) { Write-RowWarning $w }
        $confErrors = [System.Collections.Generic.List[string]]::new()
        foreach ($e in @($conf.Errors)) { $confErrors.Add([string]$e) }
        if ($Mode -eq 'Cycle') {
            # Two selected rows naming one appliance,
            # or (in place) one VM to shut down, would take it down twice in one
            # block; 0.11.6: a replacement under the name of the old VM
            # of another row, every enabled row counting (-Only and
            # -Environment do not switch it off). The function returns the texts, or an object carrying them.
            # Under -NoVCenterCheck no vCenter lookup backs the rule,
            # so every row of the workbook with a Name counts, enabled or not, by its line, with the name
            # its NewName column gives a VM too (-WorkbookRows). -Launched: the clause of a resume.
            # With a blank NewName cell the name= of the INI of
            # such a row is the name of the VM of its deployment, and counts as well (-IniNames).
            # A row whose INI targets another vCenter Server than a replacement takes no part for it (-RowHosts), with
            # the lookup on and under -NoVCenterCheck.
            $cc = Get-UagCycleRowConflicts -Rows @($plan) -InPlace:$InPlace -Plans @($plan | ForEach-Object { $deployPlans[$_.Name] }) -OldVmRows @($enabledRows) `
                      -WorkbookRows $(if ($NoVCenterCheck) { @($allRows) } else { @() }) -Launched $launchedNames `
                      -IniNames $(if ($NoVCenterCheck) { Get-UagRowIniNames -Rows @($allRows) -IniRoot $iniRoot } else { @{} }) `
                      -RowHosts (Get-UagRowTargetHosts -Rows @($allRows) -IniRoot $iniRoot)
            $ccErrors = @(if ($null -ne $cc -and $cc -isnot [string] -and $cc -isnot [array] -and $cc.PSObject.Properties['Errors']) { $cc.Errors } else { $cc })
            foreach ($e in $ccErrors) { if ($e) { $confErrors.Add([string]$e) } }
        }
        if ($confErrors.Count -gt 0) {
            Write-UiBlank
            Write-UiWarn '  Validation failed:'
            foreach ($e in $confErrors) { Write-ErrorEntry -Message "  $e" -Stage 'validation' }
            throw "$($confErrors.Count) validation error(s). Nothing was done."
        }
    }
    $ordered = @(Get-UagOrderedRows -Rows @($plan))
    Write-UiRunSection -Title 'Rows' -Lazy
    if ($Mode -eq 'Import' -and $noJson.Count -gt 0) {
        Write-UiWarn "  SKIPPED, no export file for $($noJson.Count) appliance(s) (unchanged):"
        Write-UiBlank
        Write-UiTable -Rows @($noJson | ForEach-Object { [pscustomobject]@{ Row = [string]$_.Line; Name = [string]$_.Name; Environment = [string]$_.Environment; Fqdn = [string]$_.Fqdn; Port = [string]$_.Port } }) -Columns @('Row', 'Name', 'Environment', 'Fqdn', 'Port') -Headers @{ Row = 'Sheet row' }
    }
    if ($ordered.Count -eq 0) {
        if ($Mode -eq 'Import' -and $noJson.Count -gt 0) { Write-UiBlank; Write-UiNote '  None of the selected appliances has an export file; nothing to import.' }
        else { Write-UiNote '  No row selected. Nothing to do.' }
        Write-AuditEntry -Outcome NOTHING -Stage 'selection' -Rows 0
        exit 2
    }
    if ($Mode -eq 'Import' -and $noJson.Count -gt 0) { Write-UiBlank }
    Write-UiInfo "  $Mode, $($ordered.Count) appliance(s):"
    Write-UiBlank
    # The first column is the row of the sheet (the 'row N' of every message on a row);
    # the tables after this one name a row by its Name.
    Write-UiTable -Rows @($ordered | ForEach-Object { [pscustomobject]@{ Row = [string]$_.Line; Name = [string]$_.Name; Environment = [string]$_.Environment; Fqdn = [string]$_.Fqdn; Port = [string]$_.Port
                                                                         Auth = $(if ($_.AuthMode) { [string]$_.AuthMode } else { 'JWT' }); Order = [string]$_.Order; Pair = [string]$_.Pair; IniFile = [string]$_.IniFile } }) `
        -Columns @('Row', 'Name', 'Environment', 'Fqdn', 'Port', 'Auth', 'Order', 'Pair', 'IniFile') -Headers @{ Row = 'Sheet row' }

    # -Browser serves the SAML rows and, in Deploy and Cycle, every replacement
    # whose INI turns admin SAML on (its verification is a browser login), and
    # in a cycle the import allowed to turn admin SAML on (0.10.1).
    $browserUse = @($ordered | Where-Object { $_.AuthMode -eq 'SAML' }).Count
    if ($Mode -in @('Deploy', 'Cycle')) {
        $browserUse += @($ordered | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ -and $null -ne (Get-UagProp $_ 'Ini') -and ((Get-UagSectionValue -Ini $_.Ini -Section 'adminSAMLSettings' -Key 'enable') -ieq 'true') }).Count
        if ($Mode -eq 'Cycle' -and $ImportAfterDeploy -and $AllowAdminSamlChange) { $browserUse++ }
    }
    if ($Browser -and $browserUse -eq 0 -and -not $settingsUsed.Contains('Browser')) { Write-UiNote "  [ignored] -Browser: no selected row uses AuthMode SAML$(if ($Mode -in @('Deploy', 'Cycle')) { ', and no INI turns admin SAML on' })." }

    # ---- Import pre-flight: dry run, preview, confirmation (before any run folder) ----
    if ($Mode -eq 'Import') {
        if (-not $Apply) {
            $credUser = ''
            if ($TestConnection) {
                Write-UiRunSection -Title 'Connection test' -Lazy
                $cred = $null
                if (@($ordered | Where-Object { $_.AuthMode -ne 'SAML' }).Count -gt 0) {
                    $cred = Get-UagCredential -Credential $Credential -SecretName $SecretName -FromManifest:($vaultFromManifest -contains 'SecretName') -Message 'UAG local admin (read-only connection test)'
                    $credUser = $cred.UserName
                    Register-Secret $cred.GetNetworkCredential().Password
                }
                if ($script:UagSamlSessions.Count -eq 0) { $script:UagSamlSessions = Get-UagSamlSessionMap -Rows $ordered -Browser $Browser -TimeoutSec $script:RequestTimeout -SkipCertificateCheck:$SkipCertificateCheck }
                $previewCtx = @{ Credential = $cred; TimeoutSec = $script:RequestTimeout; SkipCertificateCheck = [bool]$SkipCertificateCheck
                                 SamlSessions = (ConvertTo-UagSamlSessionTable -Map $script:UagSamlSessions); Browser = [string]$Browser; InProcess = $true }
                foreach ($row in $ordered) {
                    $base = "https://$($row.Fqdn):$($row.Port)"
                    $auth = $null
                    try {
                        $auth = Open-UagRowAuth -Row $row -Context $previewCtx -BaseUri $base
                        $live = Get-UagAggregate -Auth $auth
                        $d = @(Compare-UagIdentity -FileSettings $row.Object -LiveSettings $live.Object)
                        if ($d.Count -eq 0) { Write-UiOk "  [reachable, same appliance] $($row.Name) $($row.Fqdn):$($row.Port)" }
                        elseif ($AllowCrossAppliance) {
                            Write-UiNote "  [reachable, IDENTITY DIFFERS] $($row.Name) $($row.Fqdn):$($row.Port): $($d -join '; ') - the import would proceed (-AllowCrossAppliance)"
                            Write-UagCrossApplianceNotes -FileSettings $row.Object -LiveSettings $live.Object
                        }
                        else { Write-UiWarn "  [reachable, IDENTITY DIFFERS] $($row.Name) $($row.Fqdn):$($row.Port): $($d -join '; ') - the import would be refused (pass -AllowCrossAppliance for disaster recovery)" }
                        $samlPlan = Get-UagAdminIdpMetadataPlan -FileSettings $row.Object -LiveSettings $live.Object
                        $samlWhy = $samlPlan.Reason
                        if ($samlWhy) {
                            if ($AllowAdminSamlChange) { Write-UiNote "    admin SAML change: $samlWhy (-AllowAdminSamlChange given)" }
                            else { Write-UiWarn "    admin SAML change: $samlWhy. Refused without -AllowAdminSamlChange" }
                        } elseif ($samlPlan.Note) { Write-UiNote "    admin IdP metadata: $($samlPlan.Note)" }
                        # The IdP metadata repair offer (section F2): the case on this appliance, (a) or (b).
                        $idpPreview = Get-UagImportIdpRepairPreview -FileSettings $row.Object -SamlPlan $samlPlan -Auth $auth -AllowAdminSamlChange ([bool]$AllowAdminSamlChange)
                        if ($idpPreview) { Write-UiNote "    $idpPreview" }
                        if (@($row.AuthMethodFiles).Count -gt 0) { Write-UiText "    side objects: $(@($row.AuthMethodFiles).Count) auth-method file(s); ssh keys $(if ((Get-UagSshKeys -Settings $row.Object).Count) { 'present' } else { 'absent' })" }
                    } catch {
                        Write-ErrorEntry -Message "  [NOT reachable or refused] $($row.Name) $($row.Fqdn):$($row.Port): $($_.Exception.Message)$(Get-UagConnectionHint -Message $_.Exception.Message)" -Stage 'test-connection' -Record $_
                    } finally { Close-UagAuth -Auth $auth }
                }
            }
            Write-UiRunSection -Title 'Dry run'
            Write-UiNote "  DRY RUN: nothing was sent to any appliance. $($ordered.Count) would be imported$(if ($noJson.Count) { ", $($noJson.Count) skipped (no export file)" }). Re-run with -Apply."
            # The full walk goes on in this process when the whole word yes is
            # typed; the confirmation phrase follows as always.
            if ($fullWalk -and (Read-UagRunNow)) {
                $Apply = [switch]$true
                Write-UiInfo '  Going on in this process, as with -Apply.'
            } else {
                if ($fullWalk) { Write-UiText '  Ended as a dry run: nothing was sent and nothing was changed.' }
                Write-AuditEntry -Outcome SUCCESS -Stage 'dry-run' -Rows $ordered.Count -User $credUser
                exit 0
            }
        }
        Write-UiRunSection -Title 'Confirmation'
        Write-UiWarn "  About to OVERWRITE the live configuration of $($ordered.Count) appliance(s):"
        foreach ($r in $ordered) { Write-UiWarn "    - $($r.Name) ($($r.Fqdn))" }
        Write-UiText '  This run:'
        Write-UiText '    - takes the full backup first'
        Write-UiText '    - restarts services on apply'
        Write-UiText '    - stops at the first failure unless -ContinueOnError'
        if (-not $Force) {
            if (-not (Test-UiInteractive)) { throw 'The confirmation phrase needs a console. Pass -Force for an unattended run.' }
            $phrase = "IMPORT $($ordered.Count)"
            $ans = Read-UiInput -Prompt "Type '$phrase' to continue (anything else cancels)" -LogOnly @($phrase)
            if ($ans -cne $phrase) {
                Write-UiNote '  Canceled. Nothing was sent.'
                Write-AuditEntry -Outcome NOTHING -Stage 'confirm' -Rows $ordered.Count -Detail 'canceled at the confirmation phrase'
                exit 2
            }
        }
    }

    # ---- Deploy pre-flight: OVA check, vCenter lookup, address probe, the plan,
    #      dry run, confirmation, credentials (before any run folder) ----------------
    $deployCreds = $null; $deployParallel = $null; $newCredential = $null
    # The block plan of a cycle (set in the Cycle branch below; read by the
    # manifest and the cycle context).
    $blocks = @(); $cycleLimit = 1; $cycleWindows = $false; $cyclePrompts = @(); $childTimeoutEffective = $ChildTimeoutMinutes
    if ($Mode -in @('Deploy', 'Cycle')) {
        $plans = @($ordered | ForEach-Object { $deployPlans[$_.Name] })
        $pre = [System.Collections.Generic.List[string]]::new()
        # 0.11.8: the [AdminUserN] passwords are no child prompt when the stock script takes them
        # through -newAdminUserPwd: the parent asks for them, or reads them from the vault, before
        # any child (Get-UagDeployCredentials). Else each child asks, as the prompts predict.
        if ($pkg.NewAdminUserPwdSupported) {
            foreach ($p in $plans) { $aup = @(Get-UagProp $p 'AdminUserPrompts'); if ($aup.Count -gt 0) { $p.Prompts = @(@($p.Prompts) | Where-Object { $_ -notin $aup }) } }
        }
        # On -Resume an appliance already deployed or verified is expected to
        # exist in vCenter and to answer on its addresses (Cycle: any row whose
        # deploy step is ok, and any row carrying child evidence: a child in
        # flight or one never judged; such rows are
        # judged inside the block loop by Resolve-UagInterruptedChild, and a
        # half-created VM of theirs must not fail the lookup of the others).
        $fresh = $plans
        if ($resuming) {
            if ($Mode -eq 'Cycle') {
                $fresh = @($plans | Where-Object {
                    $st = Get-UagState -RunDir $runDir -Name $_.Name
                    $deployOk = ($st -and $st.steps.PSObject.Properties['deploy'] -and $st.steps.deploy.result -eq 'ok')
                    -not $deployOk -and -not (Get-UagChildEvidence -Plan $_ -State $st -RunDir $runDir)
                })
            } else {
                $fresh = @($plans | Where-Object { $st = Get-UagState -RunDir $runDir -Name $_.Name; -not ($st -and ($st.state -in @('deployed', 'verified') -or ($st.steps.PSObject.Properties['deploy'] -and $st.steps.deploy.result -eq 'ok'))) })
            }
        }
        if ($VerifyOva) {
            Write-UiRunSection -Title 'OVA check'
            foreach ($p in ($fresh | Sort-Object Source -Unique)) {
                # The source is printed with the user information of a URL hidden (a password
                # may sit in an INI's own source), and so are the lines OVF Tool answers with.
                $shown = Hide-UagUrlUserInfo ([string]$p.Source) -Value
                Write-UiText "  ovftool --verifyOnly $shown"
                $src = if ([string]$p.Source -match '^(?i)https?://' -or [IO.Path]::IsPathRooted($p.Source)) { $p.Source } else { Join-Path $pkg.Dir $p.Source }
                $out = & $pkg.OvfToolPath --verifyOnly $src 2>&1
                if ($LASTEXITCODE -ne 0 -or ($out -join "`n") -notmatch 'File:\s+euc-unified-access-gateway-.*\.vmdk') {
                    $pre.Add("[$($p.Label)] ovftool --verifyOnly did not accept $shown (the package tests for a euc-unified-access-gateway vmdk): $(Hide-UagUrlUserInfo ((@($out | Select-Object -Last 3) | ForEach-Object { "$_" }) -join ' | '))")
                }
            }
        }
        # The vCenter credential: the one given, or the one the preparation
        # asked for when a row needed the placement discovery (asked once).
        $vcCred = if ($prepCtx -and $prepCtx.VcCred) { $prepCtx.VcCred } else { $VCenterCredential }
        $renameOldOn = ($Mode -eq 'Cycle' -and [bool]$InPlace -and [bool]$RenameOld)
        # A warning of the pre-flight carries the label of its INI in brackets:
        # it is held back under the name of its row and said once per text.
        $labelToName = @{}
        foreach ($p in $plans) { if ([string]$p.Label) { $labelToName[[string]$p.Label] = [string]$p.Name } }
        # 0.11.6: the vCenter lookup labels a row sharing its INI '<ini> (row <Name>)'; its warning is filed under this row.
        foreach ($p in $plans) { if ([string]$p.Label -and [string]$p.Name) { $labelToName["$([string]$p.Label) (row $([string]$p.Name))"] = [string]$p.Name } }
        $holdWarning = {
            param([string]$w)
            if ($w -match '^\[(?<l>[^\]]+)\] (?<m>.+)$' -and $labelToName.ContainsKey($Matches['l'])) { Add-RowWarning -Row $labelToName[$Matches['l']] -Prefix "[$($Matches['l'])] " -Message $Matches['m'] }
            else { Add-RowWarning -Message $w }
        }
        Write-UiRunSection -Title 'vCenter' -Lazy
        # 0.11.7: a resume of a run folder whose step untouched of a row reads
        # failed or skipped judges every name on the whole vCenter (Get-UagLaunchNameScope).
        if ($resuming) { $script:UagNameRuleClosed = Get-UagNameRuleClosedReason -RunDir $runDir }
        if (-not $NoVCenterCheck) {
            $oldDone = @()
            # -OldVmDone (0.10.1): the rows whose old VM
            # this run no longer needs running, so a powered-off old VM is no
            # error for them: the shutdown step ok, or the export step ok (the
            # export is the one step needing the old appliance up; a run which
            # stopped between the power-off and the state write, or a guest
            # shutdown which completed after a declined hard power-off, leaves
            # the export ok and the old VM off). The lookup reads the old VM by
            # the id the run recorded (-RunDir), so a powered-off VM is accepted
            # for such a row only as this row's own old VM.
            if ($Mode -eq 'Cycle' -and $InPlace -and $resuming) {
                $oldDone = @($fresh | Where-Object {
                    $st = Get-UagState -RunDir $runDir -Name $_.Name
                    $st -and (($st.steps.PSObject.Properties['shutdown'] -and $st.steps.shutdown.result -eq 'ok') -or ($st.steps.PSObject.Properties['export'] -and $st.steps.export.result -eq 'ok'))
                } | ForEach-Object { $_.Name })
            }
            # A resumed cycle row whose earlier attempt failed at its deploy may have left a VM
            # under the replacement's name (ovftool stopped half way): the lookup warns and the
            # redeploy replaces it instead of refusing the resume (Name -> the old VM's id).
            $redeploy = @{}
            if ($Mode -eq 'Cycle' -and $resuming) {
                foreach ($p in $fresh) {
                    $st = Get-UagState -RunDir $runDir -Name $p.Name
                    if ($st -and $st.steps.PSObject.Properties['deploy'] -and [string]$st.steps.deploy.result -ne 'ok') {
                        $redeploy[[string]$p.Name] = $(if ($st.PSObject.Properties['oldVm'] -and $st.oldVm) { [string](Get-UagProp $st.oldVm 'id') } else { '' })
                    }
                }
            }
            # 0.10.0: the old VM by its id once the run recorded it (-RunDir on a
            # resume), the rules of -RenameOld, and no second login where the
            # preparation saw one refused (-PrepareContext).
            $lookArgs = @{ Plans = @($fresh); Credential = $vcCred; AllowOverwrite = [bool]$AllowOverwrite; InPlace = ($Mode -eq 'Cycle' -and [bool]$InPlace); OldVmDone = @($oldDone); Redeploy = $redeploy
                           RenameOld = $renameOldOn; OldVmSuffix = [string]$OldVmSuffix; PrepareContext = $prepCtx; SideBySide = ($Mode -eq 'Cycle' -and -not [bool]$InPlace) }
            if ($resuming) { $lookArgs['RunDir'] = $runDir }
            $look = Invoke-UagVCenterLookup @lookArgs
            # One line per row in a table; what holds for every row once under it.
            Write-UagVCenterLookupReport -Look $look -InPlace:($Mode -eq 'Cycle' -and [bool]$InPlace)
            foreach ($w in $look.Warnings) { & $holdWarning ([string]$w) }
            $null = Write-RowWarningGroups -AllRows @($fresh | ForEach-Object { [string]$_.Name })
            foreach ($e in $look.Errors) { $pre.Add($e) }
            $vcCred = $look.Credential
        } else { Write-UiNote "  [note] -NoVCenterCheck: same-named VMs are not looked up, no VM folder is checked and check 1 is not run; uagdeploy replaces a same-named VM without a question.$(if ($Mode -eq 'Cycle') { ' The one guard of the appliances in service left is the workbook: a replacement under a name the workbook gives a VM is refused, for every row with a Name, enabled or not. A row gives a VM its VmName, else its Name, and the name of its deployment (a filled NewName, else name= of its INI), so these names must be the names vCenter holds.' })" }
        Write-UiRunSection -Title 'Address probes' -Lazy
        if (-not $NoAddressProbe) {
            $probe = Invoke-UagAddressProbe -Plans $fresh -AllowAddressInUse:$AllowAddressInUse -InPlace:($Mode -eq 'Cycle' -and $InPlace)
            # One line per address in a table; what an address in use means once
            # under it. The warning of each address still goes to the error log.
            Write-UagAddressProbeReport -Probe $probe
            foreach ($w in $probe.Warnings) { Write-ErrorEntry -Message ('[warn] ' + [string]$w) -Stage 'validation' -Quiet }
            foreach ($e in $probe.Errors) { $pre.Add($e) }
        } elseif ($Mode -eq 'Cycle' -and $InPlace) {
            # 0.11.6: in place the switch also skips the probe after
            # the old VM is off, the one check which finds another host on an address of
            # the row before the new appliance takes it.
            Write-UiNote '  [note] -NoAddressProbe: INI addresses are not probed, in place not after the old VM is off either: each new appliance is deployed onto its addresses whatever answers there.'
        } else { Write-UiNote '  [note] -NoAddressProbe: INI addresses are not probed.' }
        # 0.11.8: the password of each [AdminUserN] user of a row whose child is still to run. With
        # nobody to ask (no console, or -NoGuide) a user with no vault secret is a dry-run error.
        $adminUserNames = @($fresh | ForEach-Object { @(Get-UagProp $_ 'AdminUsers') } | Where-Object { $_ } | Sort-Object -Unique)
        if ($pkg.NewAdminUserPwdSupported) {
            if (-not (Test-UagGuide)) {
                foreach ($p in @($fresh)) {
                    foreach ($un in @(Get-UagProp $p 'AdminUsers' | Where-Object { $_ })) {
                        $hasName = ($null -ne $AdminUserSecretName -and @($AdminUserSecretName.Keys | Where-Object { [string]$_ -ieq [string]$un }).Count -gt 0)
                        if (-not $hasName) { $pre.Add("[$($p.Label)] the INI names the Admin UI user '$un' ([AdminUserN]), and nobody can be asked for its password here (no console, or -NoGuide): pass -AdminUserSecretName @{ '$un' = '<vault secret name>' }") }
                    }
                }
            }
            if ($null -ne $AdminUserSecretName) {
                foreach ($k in @($AdminUserSecretName.Keys)) { if (@($adminUserNames | Where-Object { $_ -ieq [string]$k }).Count -eq 0) { Write-UiNote "  [note] -AdminUserSecretName: '$k' is no [AdminUserN] user of a row deployed in this run; its entry is not used." } }
            }
        } elseif ($null -ne $AdminUserSecretName) {
            Write-UiNote '  [ignored] -AdminUserSecretName: the uagdeploy.ps1 in use declares no -newAdminUserPwd parameter (the 26.09 script does), so each child asks for the passwords of its [AdminUserN] users itself.'
        }
        if ($pre.Count -gt 0) {
            Write-UiRunSection -Title 'Pre-deployment checks'
            Write-UiWarn '  Pre-deployment checks failed:'
            foreach ($e in $pre) { Write-ErrorEntry -Message "  $e" -Stage 'pre-deploy' }
            throw "$($pre.Count) pre-deployment error(s). Nothing was deployed."
        }
        Write-UiRunSection -Title 'Validation'
        Write-UiOk "  Validation passed for $($plans.Count) INI file(s):"
        Write-UiBlank
        Write-UagPlanTable -Plans @($plans)
        # The prepared INIs (0.10.0): every fill with its origin, every section
        # left out. 0.11.5: the block comes laid out (Get-UagPreparedLines: the
        # fills grouped by source, keys and values in two columns) and each line
        # is printed as it is; wrapped again, a long value would break the columns.
        $prepLines = @(Get-UagPreparedLines -Plans @($plans))
        if ($prepLines.Count -gt 0) { Write-UiBlank }
        foreach ($l in $prepLines) {
            if ($l) { Write-UiLine -Color $script:ui.Text -Text $l } else { Write-UiBlank }
        }
        $allPrompts = @($plans | ForEach-Object { $_.Prompts } | Sort-Object -Unique)
        $needsVc = @($plans | Where-Object { $_.TargetInfo -and -not $_.TargetInfo.HasPassword })
        # The lines on the passwords and the prompts of the children, printed in the plan below.
        $vcPasswordLine = ''
        if ($needsVc.Count -gt 0) {
            if ($OvfToolPrompts) { $allPrompts += 'vCenter password (ovftool asks in this console, -OvfToolPrompts)' }
            elseif ($script:UagVcCredByHost.Count -gt 0) { $vcPasswordLine = '  vCenter password: the one of each vCenter Server (-VCenterCredentialByHost or the answers of this run; else -VCenterCredential or one prompt), taken once per run and handed to ovftool at launch through a launch copy of the INI; never stored in the INI.' }
            else { $vcPasswordLine = '  vCenter password: taken once per run (-VCenterCredential or one prompt) and handed to ovftool at launch through a launch copy of the INI; never stored in the INI.' }
        }
        $uemKinds = @($plans | ForEach-Object { $_.UemKinds } | Sort-Object -Unique)
        $credNeeds = $null
        $writeChildFacts = {
            # What the children are given and what they still ask for.
            # 0.10.4, credentials by need (Get-UagCredentialNeeds; $credNeeds is set once the standing
            # of a resume is read): a resume with no child left asks for no password of a deployment.
            $noChild = ($null -ne $credNeeds -and @($credNeeds.Child).Count -eq 0)
            if ($noChild) {
                if (@($credNeeds.Open).Count -eq 0) { Write-UiText '  Passwords: none is asked for; every row of the run is done.' }
                else {
                    $adminText = if (@($credNeeds.Admin).Count -gt 0) { "the admin password of the new appliances is asked for once, to sign in to $((@($credNeeds.Admin) | ForEach-Object { [string]$_.VmName }) -join ', ')" }
                                 else { 'no admin password either (the new appliances left are signed in to through the browser)' }
                    Write-UiText "  Passwords: no deployment is left in this run, so no root and no UEM password is asked for; $adminText."
                    # 0.11.6: with -NoVCenterCheck no VM is checked, so no credential is taken for it.
                    if (@($credNeeds.Open | Where-Object { $_.TargetInfo -and -not $_.TargetInfo.HasPassword }).Count -gt 0 -and -not $OvfToolPrompts -and -not $NoVCenterCheck) {
                        Write-UiText '  vCenter credential: taken once (-VCenterCredential, -VCenterCredentialByHost or one prompt) for the checks of the VMs; nothing is handed to ovftool.'
                    }
                }
            } else {
                if ($vcPasswordLine) { Write-UiText $vcPasswordLine }
                $uemNow = @(if ($null -ne $credNeeds) { $credNeeds.Child | ForEach-Object { $_.UemKinds } | Sort-Object -Unique } else { $uemKinds })
                if ($uemNow.Count -gt 0) { Write-UiText "  UEM sections in use: $($uemNow -join ', ') (the console password is asked for once per kind and passed through the module's -aw*Pwd parameters)" }
                # 0.11.8: the Admin UI users of [AdminUserN], one password per user for the whole run.
                $auNow = @(@(if ($null -ne $credNeeds) { $credNeeds.Child } else { $plans }) | ForEach-Object { @(Get-UagProp $_ 'AdminUsers') } | Where-Object { $_ } | Sort-Object -Unique)
                if ($auNow.Count -gt 0 -and $pkg.NewAdminUserPwdSupported) { Write-UiText "  Admin UI users ([AdminUserN]): $($auNow -join ', ') (one password per user for the whole run, from -AdminUserSecretName or asked for once and typed twice, passed to each child through the module's -newAdminUserPwd)" }
            }
            if (@($plans | Where-Object { $_.Quiesce }).Count -gt 0) {
                if ($Mode -eq 'Cycle') { Write-UiNote "  quiesceMode=true rows boot quiesced by design: both verifications expect 503 from the health URL$(if ($ManualCutover) { '; -ManualCutover leaves them quiesced for the operator' } else { '; the cut-over un-quiesces them after the second verification' })." }
                else {
                    # 0.11.2: what follows the verification of a Deploy.
                    $svcText = if ($IntoService) { "then each is put into service (-IntoService): un-quiesced, 200 on its health URL within $CutoverWaitSeconds s, and the seven checks once more" }
                               elseif ($StayQuiesced) { 'then each stays quiesced, out of service (-StayQuiesced), until it is un-quiesced: a -Resume of this run with -IntoService does it' }
                               else { 'then each stays quiesced, out of service, unless -IntoService is given (an apply on a console asks once)' }
                    Write-UiNote "  quiesceMode=true rows boot quiesced by design: the verification expects 503 from the health URL; $svcText."
                    # 0.11.6: -StayQuiesced keeps quiesced only what boots quiesced. A row whose
                    # INI as prepared (the override columns included) sets no quiesceMode=true is in
                    # service from its first boot, with the switch or without it: the plan names it.
                    $bootInService = @($plans | Where-Object { -not $_.Quiesce } | ForEach-Object { [string]$_.Name })
                    if ($StayQuiesced -and $bootInService.Count -gt 0) { Write-UiNote "  -StayQuiesced keeps quiesced only the rows which boot quiesced. In service from the first boot (no quiesceMode=true in the INI, the override columns included): $($bootInService -join ', ')." }
                }
            } elseif ($Mode -eq 'Deploy' -and $IntoService) {
                Write-UiNote '  -IntoService: no row boots quiesced; each appliance is confirmed in service after its verification (200 on its health URL, the seven checks once more).'
            } elseif ($Mode -eq 'Deploy' -and $StayQuiesced) {
                # 0.11.6: with no row booting quiesced the switch has nothing to keep quiesced.
                Write-UiNote '  -StayQuiesced: no row boots quiesced (no quiesceMode=true in the INIs, the override columns included), so the switch changes nothing: each appliance is in service from its first boot.'
            }
            # 0.11.6: the window given and no question to use it (set above).
            if ($Mode -eq 'Deploy' -and $cutoverIgnoredWhy) { Write-UiNote "  [ignored] -CutoverWaitSeconds: without -IntoService no appliance is put into service in this run ($cutoverIgnoredWhy, so the one question of an apply is not asked)." }
            if ($allPrompts.Count -gt 0 -and -not $noChild) {
                Write-UiNote '  Prompts the child process will still raise (answer them in the child console or window):'
                foreach ($pr in $allPrompts) { Write-UiText "    - $pr" }
            }
        }
        $plural = { param([int]$n, [string]$w) "$n $w$(if ($n -ne 1) { 's' })" }
        # 0.11.2: whether this Deploy puts its appliances into service after their verification:
        # -IntoService and -StayQuiesced decide. With neither, an apply on a console asks ONE
        # question when a selected row boots quiesced and is not in service yet; the answer is
        # recorded with the run, so its resume asks nothing again. A dry run, a run with no console
        # and -NoGuide ask nothing and leave the appliances quiesced, as before 0.11.2, and the plan
        # says how to change it.
        $cutoverIgnoredWhy = ''
        if ($Mode -eq 'Deploy') {
            $svc = Resolve-UagDeployService -Plans @($plans) -IntoService ([bool]$IntoService) -StayQuiesced ([bool]$StayQuiesced) -Apply ([bool]$Apply) -Resuming ([bool]$resuming) -RunDir ([string]$runDir)
            if ($svc.IntoService) { $IntoService = [switch]$true }
            if ($svc.StayQuiesced) { $StayQuiesced = [switch]$true }
            # 0.11.6: with neither switch the window of -CutoverWaitSeconds
            # serves a yes at the one question alone. Where no question will be asked (-NoGuide, no
            # console, or no selected row booting quiesced and still out of service) the plan says
            # the window is unused; a dry run on a console says nothing, since its apply may ask.
            if ($PSBoundParameters.ContainsKey('CutoverWaitSeconds') -and -not $IntoService -and -not $StayQuiesced -and -not $svc.Asked) {
                if ($script:UagNoGuide) { $cutoverIgnoredWhy = '-NoGuide asks nothing' }
                elseif (-not (Test-UiInteractive)) { $cutoverIgnoredWhy = 'this session has no console to ask at' }
                elseif (@(Get-UagDeployServiceRows -Plans @($plans) -Resuming ([bool]$resuming) -RunDir ([string]$runDir)).Count -eq 0) { $cutoverIgnoredWhy = 'no selected row boots quiesced and is still out of service' }
            }
        }
        Write-UiRunSection -Title 'Plan'
        # 0.10.3: the plan and the confirmation of a resume describe the rest
        # of the run, from the state files: where each row stands and where it
        # continues, by the done-tests of the loops (Get-UagCycleRowStanding,
        # Get-UagDeployRowStanding). A fresh run prints what it printed.
        $standing = $null
        if ($resuming) {
            if ($Mode -eq 'Cycle') {
                $standing = Get-UagCycleStandings -Plans $plans -RunDir $runDir -InPlace ([bool]$InPlace) -ImportAfterDeploy ([bool]$ImportAfterDeploy) -ManualCutover ([bool]$ManualCutover) -RenameOld $renameOldOn
            } else {
                $standing = [ordered]@{}
                foreach ($p in $plans) { $standing[[string]$p.Name] = Get-UagDeployRowStanding -State (Get-UagState -RunDir $runDir -Name $p.Name) -IntoService ([bool]$IntoService) }
            }
            Write-UagResumeTable -Plans @($plans) -Standing $standing
            Write-UiBlank
            # 0.10.4: which rows still need which credential, from the same standing.
            $credNeeds = Get-UagCredentialNeeds -Plans @($plans) -Standing $standing
        }
        # 0.11.22: with a child left to run, the folder of the package for its .cfg must take a file of this user.
        if ($null -eq $credNeeds -or @($credNeeds.Child).Count -gt 0) {
            $omnissaProblem = Get-UagOmnissaDirProblem
            if ($omnissaProblem) { throw "$omnissaProblem. Nothing was done." }
        }
        if ($Mode -eq 'Cycle') {
            # The cycle in blocks (0.9.0): the path of
            # the children (separate windows only when -ThrottleLimit is given
            # above 1 on Windows, no -OvfToolPrompts, and no child prompt unless
            # -AllowChildPrompts), the row table, the in-place table, the block
            # table with the minutes, the warnings and notes, then,
            # in a section of their own, the steps, the gate and the never list.
            $cycleLimit = if ($throttleBound) { $ThrottleLimit } else { 1 }
            $deployParallel = Test-UagDeployParallel -Plans $plans -ThrottleLimit $cycleLimit -OvfToolPrompts:$OvfToolPrompts -AllowChildPrompts:$AllowChildPrompts -LimitNotGiven:(-not $throttleBound)
            $cycleWindows = [bool]$deployParallel.Parallel
            $cyclePrompts = @($deployParallel.Prompts | Where-Object { $_ })
            # The effective -ChildTimeoutMinutes is 30 in a
            # cycle whose windows take prompts, when the parameter is not given.
            $childTimeoutEffective = if (-not $childTimeoutBound -and $cycleWindows -and $cyclePrompts.Count -gt 0) { 30 } else { $ChildTimeoutMinutes }
            $blocks = @(Get-UagCycleBlocks -Plans $plans)
            Write-UiInfo "  Cycle plan ($(& $plural $plans.Count 'replacement') in $(& $plural $blocks.Count 'block'); blocks one after the other, the rows of a block together):"
            Write-UiBlank
            # The script's own text table: Format-Table drops the last columns in
            # an 80-column host (the eleven columns run past it).
            $blockRows = @(foreach ($p in $plans) {
                [pscustomobject]@{ Block = [string]$p.BlockIndex; Seq = [string]$p.Seq; Pos = [string]$p.Pos; Name = [string]$p.Name; Pair = [string]$p.Row.Pair; Order = [string]$p.Row.Order
                                   Replaces = [string]$p.Row.Fqdn; Auth = $(if ($p.Row.AuthMode) { [string]$p.Row.AuthMode } else { 'JWT' }); VmName = [string]$p.VmName
                                   NewAt = $(if ($InPlace) { '(in place)' } else { [string]$p.VerifyTarget }); Quiesced = $(if ($p.Quiesce) { 'yes' } else { 'no' }) }
            })
            Write-UiTable -Rows $blockRows -Columns @('Block', 'Seq', 'Pos', 'Name', 'Pair', 'Order', 'Replaces', 'Auth', 'VmName', 'NewAt', 'Quiesced') -MaxWidth @{ Replaces = 40; NewAt = 40 }
            if ($InPlace) {
                # One line per row: the old VM, its rename, the new VM and the
                # addresses it takes; when the old VM goes down, once under the table.
                $anyRename = $false
                $inPlaceRows = @(foreach ($p in $plans) {
                    # A resumed row left out of the vCenter lookup carries no name from it: the name its state file records.
                    $oldNow = if ($p.PSObject.Properties['OldVmName']) { [string]$p.OldVmName } elseif ($resuming) { Get-UagOldVmDisplayName -State (Get-UagState -RunDir $runDir -Name $p.Name) -Row $p.Row } else { Get-UagOldVmName -Row $p.Row }
                    $renameTo = if ($renameOldOn -and $p.PSObject.Properties['OldVmRenameTo'] -and [string]$p.OldVmRenameTo -and [string]$p.OldVmRenameTo -cne $oldNow) { [string]$p.OldVmRenameTo } else { '' }
                    if ($renameTo) { $anyRename = $true }
                    [pscustomobject]@{ Row = [string]$p.Name; OldVm = $oldNow; RenamedTo = $renameTo; NewVm = [string]$p.VmName; Addresses = (@($p.Ip0, $p.Ip1, $p.Ip2 | Where-Object { $_ }) -join ', ')
                                       Now = $(if ($null -ne $standing) { [string]$standing[[string]$p.Name].Now } else { '' }) }
                })
                Write-UiBlank
                Write-UiInfo '  In place:'
                Write-UiBlank
                # The first column holds the Name of the row and is headed Name, as in the Rows, Validation and Cycle plan tables (0.10.3).
                # A resume adds what is true now for each row, as its state file records it (the column Now).
                $inPlaceCols = [System.Collections.Generic.List[string]]::new()
                foreach ($c in 'Row', 'OldVm') { $inPlaceCols.Add($c) }
                if ($anyRename) { $inPlaceCols.Add('RenamedTo') }
                foreach ($c in 'NewVm', 'Addresses') { $inPlaceCols.Add($c) }
                if ($null -ne $standing) { $inPlaceCols.Add('Now') }
                Write-UiTable -Rows $inPlaceRows -Columns @($inPlaceCols) -Headers @{ Row = 'Name'; OldVm = 'Old VM'; RenamedTo = 'Renamed to'; NewVm = 'New VM' }
                Write-UiBlank
                $slotText = if ($cycleWindows) { 'a window slot' } else { 'the console' }
                if ($null -eq $standing) {
                    Write-UiText "  Each old VM is $(if ($anyRename) { 'renamed and ' })shut down after its export, when $slotText is free; its new VM is deployed on its addresses."
                } else {
                    # A resume: only the old VMs still on are shut down, and only the rows without a replacement get one.
                    $toShut = @($plans | Where-Object { $standing[[string]$_.Name].ShutdownLeft } | ForEach-Object { [string]$_.Name })
                    $toCreate = @($plans | Where-Object { $standing[[string]$_.Name].CreateLeft } | ForEach-Object { [string]$_.Name })
                    $offCreate = @($toCreate | Where-Object { $_ -notin $toShut })
                    Write-UiText '  Now: as the state files of the run record it.'
                    if ($toShut.Count -gt 0) { Write-UiText "  Each old VM still on ($($toShut -join ', ')) is $(if ($anyRename) { 'renamed and ' })shut down after its export, when $slotText is free; its new VM is deployed on its addresses." }
                    if ($offCreate.Count -gt 0) { Write-UiText "  $(if ($toShut.Count -eq 0) { 'No old VM is left to shut down; the' } else { 'The' }) new VM of $($offCreate -join ', ') is deployed on its addresses (its old VM is off)." }
                    if ($toShut.Count -eq 0 -and $offCreate.Count -eq 0) { Write-UiText '  No old VM is left to shut down and no new VM is left to create.' }
                }
            }
            # What follows a guest shutdown refused or run out of its window: the question on a console, the hard stop with
            # -ForcePowerOff, a declined shutdown otherwise (no console, or a
            # console with -NoGuide).
            $hardStop = if (-not $InPlace) { '' } elseif ($ForcePowerOff) { 'force' } elseif ($guideOk) { 'ask' } elseif ($NoGuide -and (Test-UiInteractive)) { 'noguide' } else { 'decline' }
            $blockPlanArgs = @{ Blocks = $blocks; Total = $plans.Count; Limit = $cycleLimit; Windows = $cycleWindows; InPlace = [bool]$InPlace; ImportAfterDeploy = [bool]$ImportAfterDeploy
                                Prompts = $cyclePrompts; AllowChildPrompts = [bool]$AllowChildPrompts; OvfToolPrompts = [bool]$OvfToolPrompts; LimitBound = $throttleBound; ChildTimeoutGiven = $childTimeoutBound
                                TailOrder = $TailOrder; FleetCount = $enabledRows.Count; ChildTimeoutMinutes = [int]$childTimeoutEffective
                                HardStop = $hardStop; RenameOld = $renameOldOn; OldVmSuffix = [string]$OldVmSuffix }
            if ($null -ne $standing) {
                # A resume (0.10.3): each block by what is left of it, and the sign-in remark for the rows a sign-in is still opened for.
                $blockPlanArgs['Standing'] = $standing
                $blockPlanArgs['SignInNames'] = [string[]]@(Select-UagRowsForSamlLogin -Rows @($plans | ForEach-Object { $_.Row }) -Mode 'Cycle' -RunDir $runDir -Resuming $true -InPlace ([bool]$InPlace) -DrainSeconds $(if ($InPlace) { [int]$DrainSeconds } else { 0 }) |
                                                            Where-Object { $_.AuthMode -eq 'SAML' } | ForEach-Object { [string]$_.Name })
            }
            $blockPlan = Test-UagCycleBlockPlan @blockPlanArgs
            Write-UiBlank
            Write-UiInfo '  Blocks:'
            Write-UiBlank
            Write-UagCycleBlockTable -BlockPlan $blockPlan
            Write-UiBlank
            # 0.10.3: the reasons stand behind 'Why:' (the line wrapped them in a second pair of parentheses).
            # 0.11.4: a resume with no child left to run says nothing about children.
            $noChildLeft = ($null -ne $credNeeds -and @($credNeeds.Child).Count -eq 0)
            if (-not $noChildLeft) {
                if ($cycleWindows) {
                    Write-UiText "  Children: up to $cycleLimit at a time in separate windows per block (-ThrottleLimit $cycleLimit$(if ($AllowChildPrompts -and $cyclePrompts.Count -gt 0) { "; -AllowChildPrompts: each window asks: $($cyclePrompts -join '; ')" })); every other step runs in this console."
                } else {
                    Write-UiText "  Children: one after the other in this console. Why: $($deployParallel.Reason). Every other step runs in this console."
                }
            }
            & $writeChildFacts
            $planNotes = [System.Collections.Generic.List[string]]::new()
            if ($resuming -and $null -ne $manifestWindows -and $manifestWindows -ne $cycleWindows) {
                # The path is recomputed on this machine: a Windows
                # run stays resumable from macOS, and the reasons are facts of
                # this platform and these INIs.
                $nowWhere = if ($cycleWindows) { 'in separate windows' } else { 'in this console' }
                $thenWhere = if ($manifestWindows) { 'in separate windows' } else { 'in this console' }
                $why = if ($cycleWindows) { "-ThrottleLimit $cycleLimit on Windows" } else { $deployParallel.Reason }
                $planNotes.Add("this resume runs the children ${nowWhere}; the run started $thenWhere. Why: $why")
            }
            if ($TailOrder -eq 'Finish' -and -not $cycleWindows) { $planNotes.Add('-TailOrder Finish: in this console the children end one after the other, so the chains run in the row order anyway.') }
            foreach ($n in @($blockPlan.Notes)) { $planNotes.Add([string]$n) }
            # The warnings and the notes of the plan: one item each, its tag
            # the bullet, the text hanging under itself.
            if (@($blockPlan.Warnings).Count -gt 0 -or $planNotes.Count -gt 0) { Write-UiBlank }
            foreach ($w in @($blockPlan.Warnings)) { Write-UiWarn "  [warn] $w" }
            foreach ($n in $planNotes) { Write-UiNote "  [note] $n" }
            Write-UiRunSection -Title 'What happens'
            Write-UagCycleStepPlan -StepPlan (Get-UagCycleStepPlan -InPlace ([bool]$InPlace) -Windows $cycleWindows -DrainSeconds $DrainSeconds -ImportAfterDeploy ([bool]$ImportAfterDeploy) -CutoverWaitSeconds $CutoverWaitSeconds -RetireOld ([bool]$RetireOld) -ManualCutover ([bool]$ManualCutover) -TailOrder $TailOrder `
                                -RenameOld $renameOldOn -OldVmSuffix ([string]$OldVmSuffix) `
                                -Overwrite ([bool]$InPlace -and @($plans | Where-Object { @(@(Get-UagProp $_ 'OverwriteVmIds') | Where-Object { $_ }).Count -gt 0 }).Count -gt 0) `
                                -Relaxed (@($plans | Where-Object { [bool](Get-UagProp $_ 'NameRelaxed') }).Count -gt 0))
        } else {
            $deployParallel = Test-UagDeployParallel -Plans $plans -ThrottleLimit $ThrottleLimit -OvfToolPrompts:$OvfToolPrompts -AllowChildPrompts:$AllowChildPrompts
            $deployPrompts = @($deployParallel.Prompts | Where-Object { $_ })
            # 0.10.3: the reasons stand behind 'Why:' (the line wrapped them in a second pair of parentheses).
            # 0.11.4 (seen live: a resume with only the way into service left said
            # 'Children: up to 4 at a time in separate windows'): a resume with no child left to run
            # says nothing about children, and nothing about their prompts.
            $noChildLeft = ($null -ne $credNeeds -and @($credNeeds.Child).Count -eq 0)
            if (-not $noChildLeft) {
                if ($deployParallel.Parallel) { Write-UiText "  Children: up to $ThrottleLimit at a time in separate windows$(if ($AllowChildPrompts -and $deployPrompts.Count -gt 0) { "; -AllowChildPrompts: each window asks: $($deployPrompts -join '; ')" }); every new appliance is verified in this console." }
                else { Write-UiText "  Children: one after the other in this console. Why: $($deployParallel.Reason). Every new appliance is verified in this console." }
            }
            & $writeChildFacts
            foreach ($n in @(Get-UagChildPromptNotes -Prompts $deployPrompts -AllowChildPrompts:$AllowChildPrompts -LimitAboveOne:($throttleBound -and $ThrottleLimit -gt 1 -and $IsWindows) -Windows:$deployParallel.Parallel -ChildTimeoutMinutes $ChildTimeoutMinutes -TimeoutGiven:$childTimeoutBound)) {
                if (-not $noChildLeft) { Write-UiNote "  $n" }
            }
        }
        # 0.10.1: with no console a prompt of the child
        # cannot be answered, and an in-place row would have its old appliance
        # shut down before a child which stops at the prompt (or deploys with
        # an empty answer). A row whose INI predicts a module prompt, and every
        # row with -OvfToolPrompts when its target holds no vCenter password,
        # is refused for an apply without a console, unless its children run
        # in separate windows with -AllowChildPrompts (Windows, -ThrottleLimit
        # given above 1): a dry run warns. OVF Tool's fingerprint question of
        # -VerifyVCenterCertificate is a "may": a trusted certificate asks
        # nothing, and an untrusted one stops OVF Tool before it creates the
        # VM (in place the old VM is then powered on again), so it is a
        # warning, never a refusal.
        if (-not (Test-UiInteractive)) {
            $winPath = if ($Mode -eq 'Cycle') { [bool]$cycleWindows } else { [bool]$deployParallel.Parallel }
            $noConsole = [System.Collections.Generic.List[string]]::new()
            $fingerprint = 0
            # Only the rows whose child is still to be launched ($fresh): a resume which
            # only verifies again, imports or finishes starts no child and asks nothing.
            foreach ($p in @($fresh)) {
                $pr = @(@($p.Prompts) | Where-Object { $_ -and $_ -ne $script:UagFingerprintPrompt })
                if (@(@($p.Prompts) | Where-Object { $_ -eq $script:UagFingerprintPrompt }).Count -gt 0) { $fingerprint++ }
                if ($OvfToolPrompts -and $p.TargetInfo -and -not $p.TargetInfo.HasPassword) { $pr += 'the vCenter password (-OvfToolPrompts: ovftool asks in this console)' }
                if ($pr.Count -gt 0 -and -not ($winPath -and $AllowChildPrompts)) {
                    $noConsole.Add("[$($p.Label)] the child would ask for $($pr -join '; '), and this session has no console to answer at$(if ($Mode -eq 'Cycle' -and $InPlace) { ' (in place the old appliance would be shut down first)' }). Run the apply on a console, or on Windows give -ThrottleLimit above 1 with -AllowChildPrompts so each window asks")
                }
            }
            if ($noConsole.Count -gt 0 -or $fingerprint -gt 0) { Write-UiRunSection -Title 'No console' }
            if ($noConsole.Count -gt 0) {
                if ($Apply) {
                    Write-UiWarn '  Pre-deployment checks failed:'
                    foreach ($e in $noConsole) { Write-ErrorEntry -Message "  $e" -Stage 'pre-deploy' }
                    throw "$($noConsole.Count) pre-deployment error(s): a child prompt with no console to answer it. Nothing was deployed."
                }
                foreach ($e in $noConsole) { Write-UiWarn "  [warn] $e; an apply without a console is refused." }
            }
            if ($fingerprint -gt 0) { Write-UiWarn "  [warn] -VerifyVCenterCertificate with no console: OVF Tool's fingerprint question cannot be answered; when the vCenter certificate is not trusted on this machine the child stops before the VM is created$(if ($Mode -eq 'Cycle' -and $InPlace) { ', and the old VM is powered on again' })." }
        }
        if (-not $Apply) {
            Write-UiRunSection -Title 'Dry run'
            Write-UiNote "  DRY RUN: nothing was created$(if ($Mode -eq 'Cycle') { ', nothing was sent to any appliance' }). Review the plan, then re-run with -Apply."
            # 0.10.1: the line of the walk again,
            # completed with the answers given inside the dry run. A value
            # answered for some rows only stays out of the line, and the heading
            # then names what a repeat still asks for.
            if ($fullWalk -and $prepCtx) {
                $after = Get-UagGuideParametersAfterDryRun -Parameters $walk.Parameters -Context $prepCtx -Plans @($plans)
                if (@($after.Added).Count -gt 0) {
                    # A line with -Pick asks for the rows again.
                    $stillAsked = @(@($after.StillAsked) + @(if ((Get-UagGuideCommandHeading -Parameters $after.Parameters) -ne 'To repeat this run without questions:') { 'the rows (-Pick)' }))
                    $tail = if ($stillAsked.Count -gt 0) { "the same run; it still asks for $($stillAsked -join ', '):" } else { 'the same run without questions:' }
                    Write-UagGuideCommandLine -Parameters $after.Parameters -DryRun -Heading "With the answers of the dry run ($(@($after.Added) -join ', ')), $tail"
                }
                foreach ($n in @($after.Notes)) { Write-UiNote "  [note] $n" }
            }
            # The full walk goes on in this process when the whole word yes is
            # typed; the confirmation phrase follows as always.
            if ($fullWalk -and (Read-UagRunNow)) {
                $Apply = [switch]$true
                Write-UiInfo '  Going on in this process, as with -Apply.'
                # 0.11.2: the dry run of the walk asked nothing about the way into service (a dry
                # run never does); the apply it turns into asks its one question here.
                if ($Mode -eq 'Deploy') {
                    $svc = Resolve-UagDeployService -Plans @($plans) -IntoService ([bool]$IntoService) -StayQuiesced ([bool]$StayQuiesced) -Apply $true -Resuming ([bool]$resuming) -RunDir ([string]$runDir)
                    if ($svc.IntoService) { $IntoService = [switch]$true }
                    if ($svc.StayQuiesced) { $StayQuiesced = [switch]$true }
                }
            } else {
                if ($fullWalk) { Write-UiText '  Ended as a dry run: nothing was created and nothing was changed.' }
                Write-AuditEntry -Outcome SUCCESS -Stage 'dry-run' -Rows $plans.Count
                exit 0
            }
        }
        # The confirmation: the replacements one per line, what the run does
        # as short bullets, then the phrase.
        Write-UiRunSection -Title 'Confirmation'
        # 0.10.3: a resume says it continues a run, names the start of the run
        # and counts what is left, each count with its names; a count of zero
        # has no line. The phrase is computed as before (the rows selected).
        $startText = if ($resuming) { Get-UagRunStartText -Started $manifest.started } else { '' }
        if ($Mode -eq 'Cycle') {
            $largest = @($blocks | ForEach-Object { $_.Size } | Measure-Object -Maximum).Maximum
            if ($null -ne $standing) {
                $doneRows = @($plans | Where-Object { $standing[[string]$_.Name].Done }).Count
                Write-UiWarn "  About to CONTINUE the run started $startText ($(& $plural $plans.Count 'appliance') in $(& $plural $blocks.Count 'block'), the largest holds $(& $plural ([int]$largest) 'row'); $doneRows done):"
            } else {
                Write-UiWarn "  About to REPLACE $(& $plural $plans.Count 'appliance') in $(& $plural $blocks.Count 'block') (the largest holds $(& $plural ([int]$largest) 'row')):"
            }
            Write-UiBlank
            $fromWidth = 0
            foreach ($p in $plans) { if (([string]$p.Row.Fqdn).Length -gt $fromWidth) { $fromWidth = ([string]$p.Row.Fqdn).Length } }
            foreach ($p in $plans) { Write-UiLine -Color $script:ui.Warn -Text ('    ' + ([string]$p.Row.Fqdn).PadRight($fromWidth) + '  ->  ' + [string]$p.VmName + $(if ($null -ne $standing -and $standing[[string]$p.Name].Done) { '  (done)' })) }
            Write-UiBlank
            if ($null -ne $standing) {
                $left = @(Get-UagCycleResumeLeft -Plans @($plans) -Standing $standing -InPlace ([bool]$InPlace) -ImportAfterDeploy ([bool]$ImportAfterDeploy) -ManualCutover ([bool]$ManualCutover) -RenameOld $renameOldOn -OldVmSuffix ([string]$OldVmSuffix))
                if ($left.Count -gt 0) {
                    Write-UiWarn '  Left for this resume:'
                    foreach ($l in $left) { Write-UiWarn "    - $l" }
                } else { Write-UiWarn '  Nothing is left to create, to shut down, to import or to put into service: every row of the run is done.' }
            } else {
                Write-UiWarn '  This run:'
                Write-UiWarn '    - CREATES virtual machines'
                if ($renameOldOn) { Write-UiWarn "    - RENAMES each old VM to <its name>$OldVmSuffix" }
                if ($InPlace) { Write-UiWarn '    - SHUTS DOWN the appliances being replaced after their export' }
                if ($ImportAfterDeploy) { Write-UiWarn '    - IMPORTS the saved configuration into the new ones' }
                if ($InPlace) { Write-UiWarn '    - puts the new ones INTO SERVICE on the old addresses' }
                elseif ($ManualCutover) { Write-UiWarn '    - leaves the cut-over to the operator' }
                else { Write-UiWarn '    - MOVES TRAFFIC by quiesce' }
            }
        } elseif ($null -ne $standing) {
            $doneRows = @($plans | Where-Object { $standing[[string]$_.Name].Done }).Count
            $doneWord = if ($IntoService) { 'in service' } else { 'verified' }
            Write-UiWarn "  About to CONTINUE the run started $startText ($($plans.Count) UAG VM(s); $doneRows $doneWord):"
            foreach ($p in $plans) { Write-UiWarn "    - $($p.VmName)$(if ($standing[[string]$p.Name].Done) { " ($doneWord)" })" }
            $left = @(Get-UagResumeLeftLines -Items @(
                [pscustomobject]@{ Text = 'CREATES {0}'; One = 'virtual machine'; Many = 'virtual machines'; Names = @($plans | Where-Object { $standing[[string]$_.Name].CreateLeft } | ForEach-Object { [string]$_.VmName }) },
                [pscustomobject]@{ Text = 'verifies {0} again'; One = 'deployed appliance'; Many = 'deployed appliances'; Names = @($plans | Where-Object { $s = $standing[[string]$_.Name]; $s.Deployed -and -not $s.Done -and -not $s.Verified } | ForEach-Object { [string]$_.VmName }) },
                # 0.11.2: the rows this resume puts into service (un-quiesce, 200, the seven checks once more).
                [pscustomobject]@{ Text = 'puts {0} INTO SERVICE (un-quiesce)'; One = 'appliance'; Many = 'appliances'; Names = @($plans | Where-Object { $standing[[string]$_.Name].ServiceLeft } | ForEach-Object { [string]$_.VmName }) }))
            if ($left.Count -gt 0) {
                Write-UiWarn '  Left for this resume:'
                foreach ($l in $left) { Write-UiWarn "    - $l" }
                # 0.11.7: the VMs ovftool --overwrite replaces, by id (OverwriteVmIds); with no lookup the line of 0.11.6.
                $repl = Get-UagReplacesLine -Plans @($plans | Where-Object { $standing[[string]$_.Name].CreateLeft }) -AllowOverwrite ([bool]$AllowOverwrite) -NoVCenterCheck ([bool]$NoVCenterCheck)
                if ($repl) { Write-UiWarn "    - $repl" }
            } elseif ($IntoService) { Write-UiWarn '  Nothing is left: every row of the run is in service.' }
            else { Write-UiWarn '  Nothing is left to create or to verify: every row of the run is verified.' }
        } else {
            Write-UiWarn "  About to deploy $($plans.Count) UAG VM(s):"
            foreach ($p in $plans) { Write-UiWarn "    - $($p.VmName)" }
            Write-UiWarn '  This run:'
            Write-UiWarn '    - CREATES virtual machines'
            $repl = Get-UagReplacesLine -Plans @($plans) -AllowOverwrite ([bool]$AllowOverwrite) -NoVCenterCheck ([bool]$NoVCenterCheck)
            if ($repl) { Write-UiWarn "    - $repl" }
            if ($IntoService) { Write-UiWarn '    - puts each new one INTO SERVICE after its verification (un-quiesce)' }
        }
        if (-not $Force) {
            if (-not (Test-UiInteractive)) { throw 'The confirmation phrase needs a console. Pass -Force for an unattended run.' }
            $phrase = "$($Mode.ToUpperInvariant()) $($plans.Count)"
            # The phrase of a resume counts as the phrase of its run did: every selected row, whatever is left for it.
            if ($resuming) { Write-UiText "  The number in the phrase counts every selected row of the run ($($plans.Count)), the rows already $(if ($Mode -eq 'Cycle') { 'done' } elseif ($IntoService) { 'in service' } else { 'verified' }) included." }
            $ans = Read-UiInput -Prompt "Type '$phrase' to continue (anything else cancels)" -LogOnly @($phrase)
            if ($ans -cne $phrase) {
                Write-UiNote '  Canceled. Nothing was deployed.'
                Write-AuditEntry -Outcome NOTHING -Stage 'confirm' -Rows $plans.Count -Detail 'canceled at the confirmation phrase'
                exit 2
            }
        }
        Write-UiRunSection -Title 'Credentials' -Lazy
        # 0.10.4, credentials by need: a resume asks only for what its rows still need
        # (Get-UagCredentialNeeds). A fresh run needs everything, as before.
        $needArgs = @{}
        if ($null -ne $credNeeds) { $needArgs = @{ ChildPlans = @($credNeeds.Child); AdminPlans = @($credNeeds.Admin); OpenPlans = @($credNeeds.Open) } }
        $deployCreds = Get-UagDeployCredentials -Plans $plans -RootPassword $RootPassword -AdminPassword $AdminPassword -RootSecretName $RootSecretName -AdminSecretName $AdminSecretName `
                            -UemPassword $UemPassword -VCenterCredential $vcCred -OvfToolPrompts:$OvfToolPrompts -AdminSecretFromManifest:($vaultFromManifest -contains 'AdminSecretName') -RootSecretFromManifest:($vaultFromManifest -contains 'RootSecretName') `
                            -NoVCenterCheck:$NoVCenterCheck -ExtraAdminSecretName $AdminUserSecretName -ExtraAdminPreAnswer:([bool]$pkg.NewAdminUserPwdSupported) -ExtraAdminFromManifest:$adminUserFromManifest @needArgs
        $vcCaptured = [bool]($deployCreds.VcCred -or ($deployCreds['VcByHost'] -and -not $OvfToolPrompts))
        if ($deployCreds.Launch) {
            Write-UiOk "  Passwords captured once (root, admin$(if ($deployCreds.UemKinds.Count) { ', UEM: ' + ($deployCreds.UemKinds -join ', ') })$(if (@($deployCreds.AdminUsers).Count) { ', Admin UI users: ' + (@($deployCreds.AdminUsers) -join ', ') })); they reach every child through environment variables."
            # 0.11.6: with -OvfToolPrompts no launch copy carries the vCenter password; the
            # credential serves the script's own vCenter calls alone (none with -NoVCenterCheck).
            if ($vcCaptured -and -not $OvfToolPrompts) { Write-UiOk '  vCenter password captured once; it reaches ovftool through a launch copy of each INI, deleted after the child.' }
            elseif ($OvfToolPrompts -and $deployCreds.VcCred -and -not $NoVCenterCheck) { Write-UiOk '  vCenter credential captured once, for the script''s own vCenter calls; ovftool asks for the vCenter password in this console (-OvfToolPrompts).' }
        } else {
            if ($deployCreds.AdminSecure) { Write-UiOk '  No deployment is left in this run: no root and no UEM password was asked for. The admin password signs in to the new appliances already deployed.' }
            else { Write-UiOk '  No deployment is left in this run: no root, admin or UEM password was asked for.' }
            # 0.11.6: with -NoVCenterCheck no VM is checked in vCenter, so the line would not be true.
            if ($vcCaptured -and -not $NoVCenterCheck) { Write-UiOk '  vCenter credential captured once, for the checks of the VMs; nothing is handed to ovftool.' }
        }
        # The new appliances are verified with the admin password the deploy sets;
        # the cycle keeps the run credential for the old appliances. None when the
        # run had no need to ask (0.10.4): a sign-in with the local admin of a new
        # appliance then asks late, once (Get-UagNewAdminCredential).
        $newCredential = if ($deployCreds.AdminSecure) { [pscredential]::new('admin', $deployCreds.AdminSecure) } else { $null }
        $script:UagNewAdminCredential = $newCredential; $script:UagNewAdminDeclined = $false
        # 0.11.6: an admin vault name the resume took back and left unread (no row
        # needed it then) is read by a late sign-in (Get-UagNewAdminCredential) before it asks.
        $script:UagNewAdminSecretName = if (-not $newCredential -and $vaultFromManifest -contains 'AdminSecretName') { [string]$AdminSecretName } else { '' }
        $script:UagNewAdminSecretFailed = ''
        if ($Mode -eq 'Deploy') { $Credential = $newCredential }
    }

    # ---- Run folder --------------------------------------------------------------
    if (-not $resuming) {
        $paramRecord = @{ Mode = $Mode; Only = @($Only); OnlyPicked = [bool]$onlyPicked; Environment = @($Environment); ThrottleLimit = $ThrottleLimit; TimeoutSec = $TimeoutSec
                          NoIni = [bool]$NoIni; Redact = [bool]$Redact; SkipCertificateCheck = [bool]$SkipCertificateCheck; AdminUIINI = [bool]$AdminUIINI
                          NoCertificates = [bool]$NoCertificates; NoSamlMetadata = [bool]$NoSamlMetadata; SamlSpHostName = [string]$SamlSpHostName
                          ExpectRelease = [string]$ExpectRelease; VerifyPollSeconds = $VerifyPollSeconds; ServiceWaitMinutes = $ServiceWaitMinutes
                          # 0.10.1: the INI folder as resolved (a relative -IniFolder would
                          # resolve elsewhere from another current folder on -Resume), and the
                          # two log paths when given, so a resume writes to the same logs.
                          IniFolder = $(if ($IniFolder) { [string]$iniRoot } else { '' })
                          # A log path or an output folder of the settings
                          # file is recorded as one of the command line is, so a resume keeps the same.
                          AuditLog = $(if (($PSBoundParameters.ContainsKey('AuditLog') -or $settingsUsed.Contains('AuditLog')) -and $script:AuditPath) { [IO.Path]::GetFullPath([string]$script:AuditPath) } else { '' })
                          ErrorLog = $(if (($PSBoundParameters.ContainsKey('ErrorLog') -or $settingsUsed.Contains('ErrorLog')) -and $script:ErrorPath) { [IO.Path]::GetFullPath([string]$script:ErrorPath) } else { '' })
                          # 0.10.3: -NoConsoleLog, so a resume keeps no console log either (the
                          # default error log, errors.log of the run folder, needs no record).
                          NoConsoleLog = [bool]$NoConsoleLog
                          # 0.10.4: the browser of the sign-ins and its profile, so a resume signs in the same way.
                          Browser = [string]$Browser; BrowserProfileDir = [string]$script:UagSamlProfileGiven; SharedBrowserProfile = [bool]$SharedBrowserProfile; FreshBrowserProfile = [bool]$FreshBrowserProfile; NoBell = [bool]$NoBell; SignInAnswerMinutes = [int]$SignInAnswerMinutes
                          # 0.11.9: whether the names of the vault secrets are shown, so a resume shows the same.
                          ShowSecretNames = [bool]$script:UagShowSecretNames
                          FromRun = [string]$importRunDir; JsonFolder = [string]$JsonFolder; Apply = [bool]$Apply; AllowCrossAppliance = [bool]$AllowCrossAppliance
                          # 0.11.6: the sheet (none for a .csv), the output folder as resolved
                          # (when given), the newest-file switch of an Import and the names of the vault
                          # secrets in effect (a name a credential or a password given beside it won over
                          # is left out). A name is no secret; the secret itself never enters the manifest.
                          WorksheetName = $(if ([IO.Path]::GetExtension($Workbook) -ine '.csv') { [string]$WorksheetName } else { '' })
                          OutputRoot = $(if ($PSBoundParameters.ContainsKey('OutputRoot') -or $settingsUsed.Contains('OutputRoot')) { [string](Resolve-UagUserPath -Path $OutputRoot) } else { '' })
                          # The name of the local admin secret joins the manifest
                          # once its read succeeded (the Sign-ins section below), so a text typed as a vault
                          # name which is no readable secret never stays in the manifest or in summary.txt.
                          # The root and admin secrets are read before this manifest is written.
                          AllowNewest = [bool]$AllowNewest; SecretName = ''
                          RootSecretName = $(if ($RootPassword) { '' } else { [string]$RootSecretName }); AdminSecretName = $(if ($AdminPassword) { '' } else { [string]$AdminSecretName })
                          AllowAdminSamlChange = [bool]$AllowAdminSamlChange; ClearQuiesceMode = [bool]$ClearQuiesceMode; NoSideObjects = [bool]$NoSideObjects
                          ContinueOnError = [bool]$ContinueOnError; SettleTimeoutMinutes = $SettleTimeoutMinutes; SettleStableCount = $SettleStableCount; SettlePollSeconds = $SettlePollSeconds
                          # The IdP metadata repair offer (section F2): the consent of the run so far,
                          # the switch or a yes at its one question, so a resume carries it.
                          RepairIdpMetadata = [bool](Get-UagIdpRepairConsentOrigin)
                          UagDeployScript = $(if ($pkg) { $pkg.ScriptPath } else { '' }); OvfToolPath = $(if ($pkg) { $pkg.OvfToolPath } else { '' }); PackageRelease = [string]$PackageRelease
                          VerifyOva = [bool]$VerifyOva; AllowOverwrite = [bool]$AllowOverwrite; AllowAddressInUse = [bool]$AllowAddressInUse; AllowPasswordInTarget = [bool]$AllowPasswordInTarget
                          NoVCenterCheck = [bool]$NoVCenterCheck; NoAddressProbe = [bool]$NoAddressProbe; OvfToolPrompts = [bool]$OvfToolPrompts
                          ChildTimeoutMinutes = $childTimeoutEffective; ChildTimeoutMinutesGiven = [bool]$childTimeoutBound; BootTimeoutMinutes = $BootTimeoutMinutes
                          ImportAfterDeploy = [bool]$ImportAfterDeploy; ManualCutover = [bool]$ManualCutover; RetireOld = [bool]$RetireOld; CutoverWaitSeconds = $CutoverWaitSeconds
                          InPlace = [bool]$InPlace; ShutdownWaitSeconds = $ShutdownWaitSeconds; DrainSeconds = $DrainSeconds
                          # 0.11.2: the into-service decision of a Deploy (the switch, or the answer to its one
                          # question) and the in-service expectation of a Verify, so a resume keeps both.
                          IntoService = [bool]$IntoService; StayQuiesced = [bool]$StayQuiesced; InService = [bool]$InService
                          # 0.10.0: the placement, the
                          # rename, the hard stop, the certificate switch and Intelligence. Of
                          # -IntelligenceCredentials the name and the file path of each entry, the
                          # files answered at the credentials question included (0.10.1); never
                          # a file's content.
                          # 0.11.0: the folder of the baselines as resolved (as -IniFolder is), when it was given, and the switch of an Export.
                          BaselineFolder = $(if ($BaselineFolder) { [string]$baselineRoot } else { '' }); SaveBaseline = [bool]$SaveBaseline
                          OvaPath = [string]$OvaPath; VCenter = [string]$VCenter; DatacenterFolder = [string]$DatacenterFolder; DatacenterFolderGiven = [bool]$datacenterFolderGiven
                          NoPlacementDiscovery = [bool]$NoPlacementDiscovery; RenameOld = [bool]$RenameOld; OldVmSuffix = [string]$OldVmSuffix; ForcePowerOff = [bool]$ForcePowerOff
                          VerifyVCenterCertificate = [bool]$VerifyVCenterCertificate; NoIntelligence = [bool]$NoIntelligence
                          # 0.11.8: the settings file read (its path, never its content), '' for none; a resume reads it again.
                          SettingsFile = [string]$settingsPath
                          # 0.11.8: the vault secret names of the [AdminUserN] users (user -> name), never a secret.
                          # Only the entries whose secret was read, as
                          # with -SecretName: a password typed as a name never stays in the manifest.
                          AdminUserSecretName = $(if ($Mode -in @('Deploy', 'Cycle') -and $deployCreds -is [hashtable] -and $deployCreds.ContainsKey('AdminUserSecretRead') -and $null -ne $deployCreds['AdminUserSecretRead'] -and @($deployCreds['AdminUserSecretRead'].Keys).Count -gt 0) { $au0 = [ordered]@{}; foreach ($k in @($deployCreds['AdminUserSecretRead'].Keys | Sort-Object)) { $au0[[string]$k] = [string]$deployCreds['AdminUserSecretRead'][$k] }; $au0 } else { $null })
                          IntelligenceCredentials = (Get-UagManifestIntelligence -Given $intelFiles -Context $prepCtx)
                          # The cycle in blocks (0.9.0): whether the
                          # limit was given, the prompt switch, the tail order, the path taken
                          # and the block composition the resume compares against.
                          ThrottleLimitBound = [bool]$throttleBound; AllowChildPrompts = [bool]$AllowChildPrompts; TailOrder = [string]$TailOrder
                          Windows = [bool]$(if ($Mode -eq 'Cycle') { $cycleWindows } elseif ($deployParallel) { $deployParallel.Parallel } else { $false })
                          Blocks = @($blocks | ForEach-Object { [ordered]@{ key = [string]$_.Key; index = [int]$_.Index; members = @($_.Members | ForEach-Object { [string]$_.Name }) } })
                          VCenterUser = $(if ($deployCreds -and $deployCreds.VcCred) { Protect-Text ([string]$deployCreds.VcCred.UserName) } elseif ($VCenterCredential) { Protect-Text ([string]$VCenterCredential.UserName) } else { '' }) }
        Write-UiRunSection -Title 'Run folder' -Lazy
        $runDir = Initialize-UagRun -OutputRoot $OutputRoot -Mode $Mode -WorkbookPath $Workbook -Rows $ordered -Parameters $paramRecord
        # 0.10.3: the run has its folder: the error log and the console log
        # open in it, with everything held since the start of the process.
        Open-UagRunRecords -RunDir $runDir -Mode $Mode
    } else {
        Write-UiRunSection -Title 'Run folder' -Lazy
        Open-UagRunRecords -RunDir $runDir -Mode $Mode -Resumed
        foreach ($r in $ordered) { if (-not (Get-UagState -RunDir $runDir -Name $r.Name)) { $null = Write-UagState -RunDir $runDir -Row $r -State 'pending' -Mode $Mode } }
        # 0.11.2: an into-service decision taken on this resume (a switch first given now, or the
        # answer to the question) joins the parameters of the run, so the next resume keeps it.
        if ($Mode -eq 'Deploy' -and ($IntoService -or $StayQuiesced)) { Write-UagRunManifestParameter -RunDir $runDir -Values @{ IntoService = [bool]$IntoService; StayQuiesced = [bool]$StayQuiesced } }
    }
    # The run names its folder once; the file lines of the rows then give
    # their paths relative to it (Format-UiRunPath).
    $script:UiRunDir = [string]$runDir
    Write-UiText "  Run folder: $runDir"
    Write-UiText '  The files of this run are named below by their path under this folder.'
    if ($Mode -in @('Deploy', 'Cycle')) {
        # The prepared INIs (0.10.0) are written as soon as the run
        # folder exists: deploy/<Name>/<vm>.prepared.ini with the step prepare,
        # every row before the first child, so a resume finds each one and asks
        # nothing again. A row whose INI needed no fill deploys from the
        # administrator's INI as before; a resumed row keeps its file.
        foreach ($p in @($ordered | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ })) {
            $written = Save-UagPreparedIni -Plan $p -RunDir $runDir
            $prep = Get-UagProp $p 'Prepared'
            if ($prep -and $prep.Changed -and -not $prep.Reused) { Write-UiText "  Prepared INI of $($p.Name): $(Format-UiRunPath -Text ([string]$written))" }
        }
        # 0.11.7: what vCenter listed under the name of each new VM whose
        # child is still to run, before the first child, so check 1 tells the VM of the child
        # from a VM seen before the launch. A row outside $fresh keeps the record of the process
        # which launched its child. A dry run writes nothing (it has no run folder).
        # A resumed Deploy row whose earlier child belonged to a stopped process has the VMs kept
        # for it read first (Invoke-UagDeployResumeKeptCheck); a change stops every launch of this
        # process and closes the per-folder rule of the run folder.
        if ($Mode -eq 'Deploy' -and $resuming -and -not $NoVCenterCheck) {
            # 0.11.7: every row of the run, a row deployed
            # already included (a kill between the record of its child and the check after it).
            foreach ($kr in @(Invoke-UagDeployResumeKeptCheck -Plans @($ordered | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ }) -RunDir $runDir -VcCred $vcCred)) { $results.Add($kr) }
            if ($script:UagLaunchStop -or $script:UagEarlierChildRuns.Count -gt 0) { $script:UagNameRuleClosed = Get-UagNameRuleClosedReason -RunDir $runDir }
        } elseif ($Mode -eq 'Deploy' -and $resuming) {
            # Under -NoVCenterCheck no VM is read, but an earlier child still running is told all the
            # same (its pid or its transcript), so no second child is launched under its name.
            Register-UagEarlierChildRuns -Plans @($ordered | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ }) -RunDir $runDir
        }
        # 0.11.7: a row whose earlier child may still run keeps its record.
        foreach ($p in @($fresh | Where-Object { $_ -and -not $script:UagEarlierChildRuns.ContainsKey([string]$_.Name) })) { Save-UagNameSeenRecord -RunDir $runDir -Plan $p -By 'lookup' }
    }
    # The run stamp names the export files: the folder's own stamp, or, for a run
    # folder copied or renamed before a -Resume, the manifest's start time.
    $stamp = Split-Path -Leaf $runDir
    if ($stamp -match '^(\d{8}-\d{6})') { $stamp = $Matches[1] }
    else {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        try { $startedAt = [datetime](Read-UagRunManifest -RunDir $runDir).started; $stamp = $startedAt.ToString('yyyyMMdd-HHmmss') } catch { $null = $_ }
    }

    # ---- Credential and the SAML sessions ------------------------------------------
    # The local admin credential is asked for when a selected row uses it
    # (JWT or Basic); Deploy takes the admin password of the deploy (set as
    # $Credential above, so nothing is asked). The browser login of the SAML
    # rows happens here, once per IdpGroup, before the fleet loop of Export,
    # Verify and Import.
    # 0.10.3, a cycle: the local admin of the old appliances is asked for only
    # when a selected row with AuthMode JWT or Basic still has a step on its
    # old appliance (Get-UagCycleLocalAdminRows: a SAML row never reads the
    # credential, and the replacements use the admin password of the deploy);
    # a credential given (-Credential, -SecretName) is taken as before. The
    # browser sign-ins of a cycle are asked for per block, at the start of
    # each block (Invoke-UagCycleSignIn), no longer here for all blocks.
    $inPlaceCycle = ($Mode -eq 'Cycle' -and [bool]$InPlace)
    $drainOfRun = if ($inPlaceCycle) { [int]$DrainSeconds } else { 0 }
    if ($Mode -eq 'Cycle') {
        # 0.11.6: a vault name the resume took back counts only where a row needs it.
        $needsLocal = [bool]$Credential -or ([bool]$SecretName -and $vaultFromManifest -notcontains 'SecretName') -or
                      (@(Get-UagCycleLocalAdminRows -Plans @($ordered | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ }) -RunDir $runDir -InPlace $inPlaceCycle -DrainSeconds $drainOfRun -ManualCutover ([bool]$ManualCutover)).Count -gt 0)
    } else {
        # Deploy signs in to the new appliances alone, with the admin of the deployment; a resume
        # which had no need to ask for it (0.10.4) asks for no other credential in its place.
        # 0.11.6 (credentials by need): Export, Verify and Import read the local
        # admin, from its vault secret or a prompt, only for a row with AuthMode JWT or Basic the
        # loop of the mode still runs (Select-UagRowsForSamlLogin reads the loops' own rules), so
        # a resume whose rows are all done reads no secret and asks nothing. A credential given
        # is taken as before.
        $needsLocal = if ($Mode -eq 'Deploy') { $null -ne $newCredential } else { [bool]$Credential -or @(Select-UagRowsForSamlLogin -Rows $ordered -Mode $Mode -RunDir $runDir -Resuming $resuming | Where-Object { $_.AuthMode -ne 'SAML' }).Count -gt 0 }
    }
    Write-UiRunSection -Title 'Sign-ins' -Lazy
    $cred = $null; $credUser = ''
    if ($needsLocal) {
        $cred = Get-UagCredential -Credential $Credential -SecretName $SecretName -FromManifest:($vaultFromManifest -contains 'SecretName') -Message $(if ($Mode -eq 'Cycle') { 'UAG local admin of the appliances being replaced (the new ones use the deploy admin password)' } else { 'UAG local admin (used for every selected appliance)' })
        $credUser = $cred.UserName
        Register-Secret $cred.GetNetworkCredential().Password
        # 0.11.6: the secret was read, so its name joins the manifest of a new run.
        if (-not $resuming -and $SecretName -and -not $Credential) { Write-UagRunManifestParameter -RunDir $runDir -Values @{ SecretName = [string]$SecretName } }
    }
    if ($Mode -eq 'Cycle') {
        # With no console the run stops here, before its first block, as the prologue did: a
        # block replaced before a later block stops at its sign-ins would leave a run half done.
        $samlAhead = @(Select-UagRowsForSamlLogin -Rows $ordered -Mode $Mode -RunDir $runDir -Resuming $resuming -InPlace $inPlaceCycle -DrainSeconds $drainOfRun | Where-Object { $_.AuthMode -eq 'SAML' })
        if ($samlAhead.Count -gt 0 -and -not (Test-UiInteractive)) { throw (Get-UagSamlNoConsoleText -Count $samlAhead.Count) }
        # 0.11.6: a JWT or Basic row whose INI turns admin SAML on is not refused with no console; its warning once more, before the first block. The same for a resumed row with AuthMode SAML the refusal above no longer covers.
        if (-not (Test-UiInteractive)) { $g17 = Get-UagCycleReplacementSamlLine -Plans @($ordered | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ }) -RunDir ([string]$runDir) -InPlace $inPlaceCycle -ImportAfterDeploy ([bool]$ImportAfterDeploy) -ManualCutover ([bool]$ManualCutover) -DrainSeconds $drainOfRun; if ($g17) { Write-UiNote "  [warn] $g17"; Write-ErrorEntry -Message "[warn] $g17" -Stage 'sign-in' -Quiet } }
    } elseif ($script:UagSamlSessions.Count -eq 0) {
        # On a resume, no browser login for a row the mode's loop will skip (0.7.1).
        # Deploy never contacts the rows' appliances (a replacement gets its own login after its first boot): no prologue there (0.7.2).
        # Always an array: an empty result assigned from a pipeline is $null, and a $null to the
        # mandatory -Rows would prompt (seen in the end-to-end Deploy test of 0.7.2).
        $loginRows = @()
        if ($Mode -ne 'Deploy') {
            $loginRows = @(Select-UagRowsForSamlLogin -Rows $ordered -Mode $Mode -RunDir $runDir -Resuming $resuming)
            # 0.10.3: the rows without a login are named with the true reason (the line had called them 'already finished').
            foreach ($l in @(Get-UagSamlLoginSkipLines -Rows $ordered -Mode $Mode -RunDir $runDir -Resuming $resuming)) { Write-UiText "  $l" }
        }
        $script:UagSamlSessions = Get-UagSamlSessionMap -Rows $loginRows -Browser $Browser -TimeoutSec $script:RequestTimeout -SkipCertificateCheck:$SkipCertificateCheck
    }
    Write-UagRunLog -RunDir $runDir -Text "start mode=$Mode user=$(if ($credUser) { $credUser } else { 'saml' }) rows=$($ordered.Count) resume=$resuming saml=$(if ($Mode -eq 'Cycle') { 'per-block' } else { $script:UagSamlSessions.Count })"

    # ---- Dispatch ----------------------------------------------------------------
    # One section for the work of the mode (the cycle prints one per block,
    # Invoke-UagCycleBlock); announced only, so a run with nothing left to do
    # prints no empty heading.
    if ($Mode -ne 'Cycle') { Write-UiRunSection -Title $(switch ($Mode) { 'Export' { 'Export' } 'Verify' { 'Verification' } 'Import' { 'Import' } default { 'Deployment' } }) -Lazy }
    else { Write-UiRunSection -Title 'Cycle' -Lazy }
    switch ($Mode) {
        'Export' {
            foreach ($res in (Invoke-UagExportMode -Rows $ordered -RunDir $runDir -Cred $cred -Stamp $stamp -ThrottleLimit $ThrottleLimit -Resuming $resuming)) { $results.Add($res) }
            # 0.11.0: with -SaveBaseline the export of each row exported (or found exported by a
            # resume) becomes its baseline. A failed row keeps the baseline it had.
            if ($SaveBaseline) { Save-UagRunBaselines -Rows $ordered -RunDir $runDir -BaselineRoot $baselineRoot }
        }
        'Verify' {
            foreach ($res in (Invoke-UagVerifyMode -Rows $ordered -RunDir $runDir -Cred $cred -ThrottleLimit $ThrottleLimit -Resuming $resuming)) { $results.Add($res) }
        }
        'Import' {
            foreach ($res in (Invoke-UagImportMode -Rows $ordered -NoJson @($noJson) -RunDir $runDir -Cred $cred -Stamp $stamp -Resuming $resuming)) { $results.Add($res) }
        }
        'Deploy' {
            $pwshExe = [Environment]::ProcessPath
            if (-not $pwshExe -or (Split-Path -Leaf $pwshExe) -notmatch '^pwsh') { throw "This process is not pwsh ($pwshExe); the children need PowerShell 7." }
            $deployCtx = @{ RunDir = $runDir; DeployScriptPath = $pkg.ScriptPath; DeployDir = $pkg.Dir; OvfToolPath = $pkg.OvfToolPath; PwshExe = $pwshExe
                            Credential = $cred; RootPlain = $deployCreds.RootPlain; AdminPlain = $deployCreds.AdminPlain; UemPlain = $deployCreds.UemPlain; VcCred = $deployCreds.VcCred
                            SamlSessions = (ConvertTo-UagSamlSessionTable -Map $script:UagSamlSessions); Browser = [string]$Browser; InProcess = $true
                            OvfToolPrompts = [bool]$OvfToolPrompts; NoVCenterCheck = [bool]$NoVCenterCheck; SkipCertificateCheck = [bool]$SkipCertificateCheck
                            TimeoutSec = $script:RequestTimeout; BootTimeoutMinutes = $BootTimeoutMinutes; BootPollSeconds = 15; VerifyPollSeconds = $VerifyPollSeconds; ServiceWaitSeconds = ([int]$ServiceWaitMinutes * 60)
                            ExpectRelease = [string]$ExpectRelease; ChildTimeoutMinutes = $ChildTimeoutMinutes
                            # 0.11.2: the way into service after the verification, and the window of its waits.
                            IntoService = [bool]$IntoService; CutoverWaitSeconds = [int]$CutoverWaitSeconds
                            # 0.11.7: -AllowOverwrite for the guard before the launch of a row let through on the per-folder ground.
                            AllowOverwrite = [bool]$AllowOverwrite
                            # 0.10.0: -noSSLVerify for the child when the package declares it and the certificate is not verified.
                            NoSslVerify = [bool]$pkg.NoSslVerify
                            # 0.11.8: the [AdminUserN] passwords through -newAdminUserPwd when the parent holds them.
                            AdminUserPlain = $deployCreds.AdminUserPlain; AdminUserPreAnswer = ([bool]$pkg.NewAdminUserPwdSupported -and [bool]$deployCreds.Launch) }
            try {
                foreach ($res in (Invoke-UagDeployMode -Plans @($ordered | ForEach-Object { $deployPlans[$_.Name] }) -RunDir $runDir -Context $deployCtx -Resuming $resuming -Parallel $deployParallel.Parallel -ThrottleLimit $ThrottleLimit)) { $results.Add($res) }
            } finally {
                $deployCtx.RootPlain = $null; $deployCtx.AdminPlain = $null; $deployCtx.UemPlain = $null; $deployCtx.AdminUserPlain = $null
                $deployCreds.RootPlain = $null; $deployCreds.AdminPlain = $null; $deployCreds.UemPlain = $null; $deployCreds.AdminUserPlain = $null
            }
        }
        'Cycle' {
            $pwshExe = [Environment]::ProcessPath
            if (-not $pwshExe -or (Split-Path -Leaf $pwshExe) -notmatch '^pwsh') { throw "This process is not pwsh ($pwshExe); the children need PowerShell 7." }
            $cycleCtx = @{ RunDir = $runDir; DeployScriptPath = $pkg.ScriptPath; DeployDir = $pkg.Dir; OvfToolPath = $pkg.OvfToolPath; PwshExe = $pwshExe
                           Credential = $cred; NewCredential = $newCredential; RootPlain = $deployCreds.RootPlain; AdminPlain = $deployCreds.AdminPlain; UemPlain = $deployCreds.UemPlain; VcCred = $deployCreds.VcCred
                           # 0.10.3: the table of the browser sessions starts empty and is filled block by block
                           # (Invoke-UagCycleSignIn); SamlGroupLeads carries the session of an IdpGroup to a later block.
                           SamlSessions = (ConvertTo-UagSamlSessionTable -Map $script:UagSamlSessions); SamlGroupLeads = @{}; Browser = [string]$Browser; InProcess = $true
                           OvfToolPrompts = [bool]$OvfToolPrompts; NoVCenterCheck = [bool]$NoVCenterCheck; SkipCertificateCheck = [bool]$SkipCertificateCheck
                           TimeoutSec = $script:RequestTimeout; BootTimeoutMinutes = $BootTimeoutMinutes; BootPollSeconds = 15; VerifyPollSeconds = $VerifyPollSeconds; ServiceWaitSeconds = ([int]$ServiceWaitMinutes * 60)
                           ExpectRelease = [string]$ExpectRelease; ChildTimeoutMinutes = $ChildTimeoutMinutes; Stamp = $stamp
                           ImportAfterDeploy = [bool]$ImportAfterDeploy; ManualCutover = [bool]$ManualCutover; RetireOld = [bool]$RetireOld; CutoverWaitSeconds = [int]$CutoverWaitSeconds
                           InPlace = [bool]$InPlace; ShutdownWaitSeconds = [int]$ShutdownWaitSeconds; DrainSeconds = [int]$DrainSeconds; NoAddressProbe = [bool]$NoAddressProbe
                           AllowAdminSamlChange = [bool]$AllowAdminSamlChange; NoSideObjects = [bool]$NoSideObjects
                           SettleTimeoutMinutes = [int]$SettleTimeoutMinutes; SettleStableCount = [int]$SettleStableCount; SettlePollSeconds = [int]$SettlePollSeconds
                           # One source with the import (0.11.6): the export of a cycle row is its rollback and the
                           # backup of its import, so it is the complete export whatever Export switch the run carries.
                           BackupOptions = (Get-UagImportBackupOptions -Stamp $stamp -TimeoutSec $script:RequestTimeout)
                           # The cycle in blocks (0.9.0): the effective limit and the path, the
                           # block switches, the predicted child prompts, the manifest's blocks
                           # and host for the resume, the row count behind every [pos/total].
                           ThrottleLimit = [int]$cycleLimit; Windows = [bool]$cycleWindows; ContinueOnError = [bool]$ContinueOnError; AllowChildPrompts = [bool]$AllowChildPrompts
                           TailOrder = [string]$TailOrder; Prompts = @($cyclePrompts); ManifestBlocks = @($manifestBlocks); ManifestHost = [string]$manifestHost; Total = [int]$ordered.Count
                           # 0.10.0: -noSSLVerify for the
                           # children, the hard stop without a question, the rename of the old VM
                           # with its suffix, and -AllowOverwrite for the guard before a launch.
                           NoSslVerify = [bool]$pkg.NoSslVerify; ForcePowerOff = [bool]$ForcePowerOff; RenameOld = [bool]$renameOldOn; OldVmSuffix = [string]$OldVmSuffix
                           AllowOverwrite = [bool]$AllowOverwrite
                           # 0.11.8: the [AdminUserN] passwords through -newAdminUserPwd when the parent holds them.
                           AdminUserPlain = $deployCreds.AdminUserPlain; AdminUserPreAnswer = ([bool]$pkg.NewAdminUserPwdSupported -and [bool]$deployCreds.Launch) }
            $cycleCtx.ChildTimeoutMinutes = [int]$childTimeoutEffective
            try {
                $cycleRun = Invoke-UagCycleMode -Plans @($ordered | ForEach-Object { $deployPlans[$_.Name] }) -RunDir $runDir -Context $cycleCtx -Resuming $resuming `
                                -ThrottleLimit $cycleLimit -ContinueOnError ([bool]$ContinueOnError) -Windows $cycleWindows -TailOrder $TailOrder
                foreach ($res in @($cycleRun.Rows)) { $results.Add($res) }
                foreach ($n in @($cycleRun.Outcomes.Keys)) { $cycleOutcomes[[string]$n] = [string]$cycleRun.Outcomes[$n] }
            } finally {
                $cycleCtx.RootPlain = $null; $cycleCtx.AdminPlain = $null; $cycleCtx.UemPlain = $null; $cycleCtx.AdminUserPlain = $null
                $deployCreds.RootPlain = $null; $deployCreds.AdminPlain = $null; $deployCreds.UemPlain = $null; $deployCreds.AdminUserPlain = $null
            }
        }
    }

    # ---- Results -----------------------------------------------------------------
    $dispatched = $true
    # 0.10.3: the results are the whole run. The steps of this process come
    # from its own rows; every step an earlier process of the run recorded in
    # a state file is a row too (Get-UagRunResults), marked earlier, so a
    # resumed run no longer writes the steps of the resume alone. A failure
    # to read or write a record is a warning: the run's own result stands.
    $allResults = @($results)
    try { $allResults = @(Get-UagRunResults -RunDir $runDir -Rows @($results)) }
    catch { Write-UiNote "  [warn] the steps of the earlier processes of this run could not be read from the state files ($(Protect-Text $_.Exception.Message)); the results hold the steps of this process" }
    try {
        Write-UagResults -RunDir $runDir -Results $allResults
        if ($null -ne $script:UagRunRecords) { $script:UagRunRecords.ResultsWritten = $true }
    } catch { Write-UiNote "  [warn] results.csv and results.json could not be written ($(Protect-Text $_.Exception.Message)); the run's own result stands" }
    $earlierSteps = @($allResults | Where-Object { [string](Get-UagProp $_ 'Process') -eq 'earlier' }).Count
    Write-UiRunSection -Title 'Results'
    Write-UiTable -Rows @($allResults | ForEach-Object { [pscustomobject]@{ Name = [string]$_.Name; Fqdn = [string]$_.Fqdn; Step = [string]$_.Step; Result = [string]$_.Result
                                                                            DurationSec = $(if ($null -ne $_.DurationSec -and "$($_.DurationSec)" -ne '') { ([double]$_.DurationSec).ToString('0.00', [cultureinfo]::InvariantCulture) } else { '' })
                                                                            Process = $(if ([string](Get-UagProp $_ 'Process') -eq 'earlier') { 'earlier' } else { '' }) } }) `
        -Columns $(if ($earlierSteps -gt 0) { @('Name', 'Fqdn', 'Step', 'Result', 'DurationSec', 'Process') } else { @('Name', 'Fqdn', 'Step', 'Result', 'DurationSec') }) -Right @('DurationSec')
    if ($earlierSteps -gt 0) {
        Write-UiBlank
        Write-UiText "  Process: 'earlier' marks a step an earlier process of this run ran, read from the state file of its row. Its duration is the one the earlier process wrote into its results; it is empty where none was written."
    }
    # The first two figures count the results rows (one per step) in every
    # mode. For Cycle the exit code, the outcome word and the three further
    # figures come from the outcome of every selected row: a row absent from the outcomes is not done.
    # 0.10.3: the exit code, the outcome and the logs count the rows of this
    # process as before ($results). The two step figures shown count the
    # steps of this process as the table lists them: the same rows, and a
    # step recorded in a state file alone (the prepared INI of a row). The
    # steps of earlier processes have a figure of their own.
    $failed = @($results | Where-Object { $_.Result -in @('failed', 'differences', 'notSettled') }).Count
    $done = @($results | Where-Object { $_.Result -in @('ok', 'skipped', 'noJson') }).Count
    $notAttempted = @($results | Where-Object { $_.Result -eq 'notAttempted' }).Count
    $shownSteps = @($allResults | Where-Object { [string](Get-UagProp $_ 'Process') -ne 'earlier' })
    $shownFailed = @($shownSteps | Where-Object { $_.Result -in @('failed', 'differences', 'notSettled') }).Count
    $shownDone = @($shownSteps | Where-Object { $_.Result -in @('ok', 'skipped', 'noJson') }).Count
    $review = 0; $action = 0; $rowsDone = 0; $rowsNotDone = 0
    Write-UiBlank
    if ($Mode -eq 'Cycle') {
        $notAttempted = 0
        foreach ($r in $ordered) {
            $o = if ($cycleOutcomes.Contains([string]$r.Name)) { [string]$cycleOutcomes[[string]$r.Name] } else { 'open' }
            switch ($o) {
                'done'         { $rowsDone++ }
                'review'       { $review++; $rowsNotDone++ }
                'actionNeeded' { $action++; $rowsNotDone++ }
                'notAttempted' { $notAttempted++; $rowsNotDone++ }
                default        { $rowsNotDone++ }
            }
        }
        $figures = @(@('Steps OK or skipped', $shownDone), @('Steps failed, not settled or with differences', $shownFailed), @('Rows for review', $review), @('Rows needing action', $action), @('Rows not attempted', $notAttempted))
    } else {
        $figures = @(@('Steps OK or skipped', $shownDone), @('Steps failed, not settled or with differences', $shownFailed))
        if ($notAttempted) { $figures += , @('Steps not attempted', $notAttempted) }
    }
    if ($earlierSteps -gt 0) { $figures += , @('Steps of earlier processes of this run', $earlierSteps) }
    # The figures of the run, one per line, the numbers in one column: the
    # steps of this process, the rows by their standing (Cycle).
    Write-UiText '  Done.'
    $labelWidth = 0; $numberWidth = 1
    foreach ($f in $figures) { if (([string]$f[0]).Length -gt $labelWidth) { $labelWidth = ([string]$f[0]).Length }; if (([string]$f[1]).Length -gt $numberWidth) { $numberWidth = ([string]$f[1]).Length } }
    foreach ($f in $figures) { Write-UiLine -Color $script:ui.Text -Text ('    ' + ("$($f[0]):").PadRight($labelWidth + 1) + '  ' + ([string]$f[1]).PadLeft($numberWidth)) }
    if ($Mode -eq 'Cycle') { Write-UiText "  Rows: $rowsDone of $($ordered.Count) in service (done)$(if ($rowsNotDone) { "; $rowsNotDone not done (failed, for review, needing action or not attempted)" })." }
    # 0.11.2: a Deploy says where its rows stand too, and how many are verified yet out of service.
    if ($Mode -eq 'Deploy') { Write-UiText (Get-UagDeployRowsLine -Plans @($ordered | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ }) -RunDir $runDir -IntoService ([bool]$IntoService)) }
    Write-UiText "  Run folder: $runDir"
    # 0.10.3: where the records of the run are, by their path under the run folder.
    if ($null -ne $script:UagRunRecords) { foreach ($l in (Get-UagRunRecordLines -RunDir $runDir)) { Write-UiLine -Color $script:ui.Text -Text $l } }
    Write-UiRunSection -Title 'Next steps' -Lazy
    if ($Mode -eq 'Import') { Write-UiText "  Rollback: -Mode Import -FromRun $(ConvertTo-UagGuideArgument -Text $runDir) -Only <Name> -Apply (the pre-change backup under import/<Name>/backup/)." }
    if ($Mode -eq 'Deploy') {
        # 0.11.2: the closing lines follow the result, and name the command which finishes the job.
        foreach ($nl in (Get-UagDeployNextLines -Plans @($ordered | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ }) -RunDir $runDir -IntoService ([bool]$IntoService))) {
            if ($nl.Kind -eq 'cmd') { Write-UiCmd $nl.Text } else { Write-UiText $nl.Text }
        }
    }
    $rollbackText = ''
    if ($Mode -eq 'Cycle' -and $InPlace) {
        # The rollback in the words of Get-UagInPlaceRollbackText, inside the sentence.
        $rollbackText = [string](Get-UagInPlaceRollbackText -RenameOld:($InPlace -and $RenameOld))
        $rollbackText = $rollbackText.Substring(0, 1).ToLowerInvariant() + $rollbackText.Substring(1).TrimEnd('.')
    }
    if ($Mode -eq 'Cycle') { $null = Write-UagStartupNotice -Plans @($ordered | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ }) -RunDir $runDir }
    # 0.10.3: the closing line of a cycle follows its result (Get-UagCycleNextText).
    if ($Mode -eq 'Cycle') { Write-UiText "  $(Get-UagCycleNextText -InPlace:$InPlace -RenameOld:$RenameOld -ManualCutover:$ManualCutover -RollbackText $rollbackText -RowsDone $rowsDone -RowsNotDone $rowsNotDone)" }
    if ($Mode -eq 'Cycle') {
        $exitCode = if ($rowsNotDone -gt 0) { 1 } else { 0 }
        $outcome = if ($exitCode -eq 0) { 'SUCCESS' } elseif ($rowsDone -gt 0) { 'PARTIAL' } else { 'FAILED' }
    } else {
        $exitCode = if ($failed -gt 0) { 1 } else { 0 }
        $outcome = if ($failed -eq 0) { 'SUCCESS' } elseif ($done -gt 0) { 'PARTIAL' } else { 'FAILED' }
    }
    # 0.11.7 (Test-UagKeptVms): a VM kept outside the folder of a new VM was gone after a child, and
    # the run launched nothing after it: never a run which ended as planned.
    if ($script:UagLaunchStop) { $exitCode = 1; if ($outcome -eq 'SUCCESS') { $outcome = 'PARTIAL' } }
    # 0.10.3: what failed, last on the console, only when a row of the run is
    # not done: per row the step, the reason, the file to open and what to do
    # next, then the command which resumes the run (Get-UagWhatFailedLines,
    # from the state files: the same text goes into summary.txt).
    try {
        $whatFailed = @(Get-UagWhatFailedLines -Standings @(Get-UagRunStandings -RunDir $runDir -Mode $Mode) -Mode $Mode -RunDir $runDir)
        if ($whatFailed.Count -gt 0) {
            Write-UiRunSection -Title 'What failed'
            Write-UiWhatFailed -Lines $whatFailed
        }
    } catch { Write-UiNote "  [warn] the section on what failed could not be built ($(Protect-Text $_.Exception.Message)); results.csv and the state files hold every step" }
    Write-UagRunLog -RunDir $runDir -Text "end outcome=$outcome ok=$done failed=$failed review=$review action=$action notAttempted=$notAttempted"
    Write-AuditEntry -Outcome $outcome -Stage $Mode -Rows $ordered.Count -User $credUser -Detail "ok=$done failed=$failed review=$review action=$action notAttempted=$notAttempted run=$runDir"
} catch {
    # The error under no heading of its own: an announced section is dropped,
    # the warnings still held back for the grouped print are shown first.
    $runError = $_
    if ($null -ne $script:UiRowWarnings -and $script:UiRowWarnings.Count -gt 0) { try { $null = Write-RowWarningGroups } catch { $null = $_ } }
    $script:UiPendingSection = ''
    Write-UiBlank
    Write-ErrorEntry -Message "ERROR: $($runError.Exception.Message)" -Stage 'run' -Record $runError
    Write-UagRunLog -RunDir $runDir -Text "error $($runError.Exception.Message)"
    Write-AuditEntry -Outcome FAILED -Stage 'run' -Rows $results.Count -User $credUser -Detail $runError.Exception.Message
    $exitCode = 1
} finally {
    # A vCenter session of the INI preparation still open (a row stopped the
    # run inside the preparation) is logged out; best effort.
    if ($prepCtx) { try { Close-UagPreparationSessions -Context $prepCtx } catch { $null = $_ } }
    # 0.10.4: the browser of the run's sign-ins is closed and its temporary profile deleted, at
    # every end and at every stop, before the records are written (so the console log has it).
    # Assigned to $null: an object on the output of a run being stopped (Ctrl+C) would end this
    # finally here, before the records of the run are written.
    try { $null = Close-UagSamlProfile } catch { $null = $_ }
    # 0.10.3: the records of the run, at every end and at every stop: this
    # block runs after the normal end, after the catch above, after an exit
    # inside the run and after Ctrl+C (no catch runs then, and nothing after
    # this block). The rows main holds are complete only when the mode
    # returned them; else the rows noted as they were made are taken. Nothing
    # in here changes the exit code or hides the error of the run.
    try { Complete-UagRunRecords -Rows $(if ($dispatched) { @($results) } else { $null }) -ExitCode $exitCode } catch { $null = $_ }
    Write-AuditEntry -Outcome FAILED -Stage 'exit' -Rows $results.Count -User $credUser -Detail 'left the run without a recorded outcome'
}
exit $exitCode
