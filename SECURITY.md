# Security of UAG-Automated-Deploy

`UAG-Automated-Deploy.ps1` handles the most sensitive credentials of a Unified Access Gateway estate:
the vCenter account, the UAG root and admin passwords, the Workspace ONE UEM console password and the
SAML admin sessions. This page says what the script does with them, what it talks to, what it cannot
protect, and how the administrator hardens a deployment. Section 15 of the guide
(`GETTING-STARTED.md`) explains the same points step by step.

## Supported versions

The latest release only. The tool is an unsupported community tool under the MIT License (see
`LICENSE`): a finding is handled on a best-effort basis, with no promised response time, and a fix
lands in a later version, recorded in `CHANGELOG.md`.

## Reporting a finding

Report a finding about this script through GitHub private vulnerability reporting on the tool's
repository (its **Security** tab, **Report a vulnerability**; the report is visible to the
maintainer only), never in a public issue, channel or forum. Include
the version (`-Help` shows it), the mode, the command line and the console text, with host names and
addresses replaced where they must stay private. Since 0.10.3 `summary.txt` in the run folder holds
the version, the mode and the parameters, and `console.log` the console text. Never include a
password, a private key, a token or an unmasked export.

In scope: the script (and its part files), its tests and build tools, and the two companion tools of
the repository. Out of scope, and reported to their vendors instead: the Unified Access Gateway
appliance, its OVA and Omnissa's deployment package (`uagdeploy.ps1`, `uagdeploy.psm1`) go to
Omnissa through its product security process; OVF Tool and vCenter to Broadcom's; the identity
provider, the browsers, PowerShell and its modules to their own maintainers.

## What the script does with secrets

- **Asked once, held in memory.** Each credential is asked for once per run (or read from a
  SecretManagement vault with `-SecretName`, `-RootSecretName`, `-AdminSecretName`) and kept in memory
  for the run only. Every value of three characters or more is registered with the mask: it reads `********` in every console
  line, log, transcript and report. A resume asks only for the credentials the
  rest of its run still needs: with no deployment left, no root and no UEM password is asked for
  or held (0.10.4). Since 0.11.6 the manifest of a run records the names of the vault secrets the
  run read, never the secrets. A resume finds the same secrets by these names and reads one
  only where a row still needs it: a resume whose rows need no credential any more reads none.
  When the computer of the resume cannot read a secret, the script says so in one note and asks
  for the credential on the console. With no console, or with `-NoGuide`, nobody can be asked:
  the resume stops, or the row which needed the secret fails, and the message names the
  parameter to give. A name given beside its credential or password, and so not used, is not
  recorded.
- **A vault name comes back only from a run folder restricted to the current user (since
  0.11.6).** Whoever can write a run folder could name another secret of the administrator's vault
  in its manifest, and a resume nobody watches would read this secret and send it where the files
  of the folder point. So a resume takes the names back only when the run folder is, at this
  moment, restricted to its owner as the script makes it: on macOS and Linux owned by the current
  user on a local disk, with no access for the group or others, and on macOS no access-list entry;
  on Windows no entry inherited from the folder above it, the owner the current user (or the
  Administrators group, or the system), and access for the current user alone. A folder on a
  share, a folder reached through a link, a folder another account can open and a folder whose
  permissions cannot be read are not restricted. The resume then prints one note naming the
  parameters to give again, never the names the manifest holds, and asks for the credentials on
  a console, or stops, as with no vault. A name given on the command line of the resume is used as
  always. The checks run on Windows, macOS and Linux with the tests of every change; a resume on an
  administrator's own computer, with a run folder on its disk and with one on a share, is not yet
  proven on a live system.
- **What else a resume takes from its run folder (since 0.11.22).** The manifest of a run also
  names the programs and the places its resume uses: the workbook, `-FromRun` and `-JsonFolder` of an
  import, `-UagDeployScript`, `-OvfToolPath`, `-Browser` given as a path, `-BrowserProfileDir`,
  `-VCenter`, `-SkipCertificateCheck`, `-AuditLog` and `-ErrorLog`. The credentials of the resume go
  to the hosts and programs named there. From a run folder restricted to the current user (the check
  of the point above) they come back as before. From any other run folder the script shows the
  values on the console and asks once whether to take them; only the whole word `yes` does. After
  any other answer, with no console, or with `-NoGuide`, they are not taken back. A resume which
  cannot do without one of them stops before anything is done and names it: the workbook, the source
  of an import, and for a `Deploy` or `Cycle` `-SkipCertificateCheck` (`-SkipCertificateCheck:$false`
  says the certificates are to be verified). A run started with `-VerifyVCenterCertificate` is
  resumed from such a folder with the switch given again. One warning says the rest: whoever can write a run folder decides what its resume
  deploys and where its credentials go, since the prepared INI, the OVA and the INI folder are
  read from it as they stand. Until 0.11.21 all of these came back from every run folder without a
  word. **Keep the run folders on a local disk of the computer which runs the script**, not on a
  share, and never resume a run folder received from somebody else.
- **The names of vault secrets are hidden by default (since 0.11.9).** A vault name says where a
  credential is kept, and one typed by mistake may be a password typed into the wrong parameter.
  So no name of `-SecretName`, `-RootSecretName`, `-AdminSecretName` or `-AdminUserSecretName`,
  from the command line, the settings file or the manifest of a resume, is printed: every console
  line, note, warning and error, `summary.txt`, `console.log`, `run.log`, `errors.log`, the results,
  the audit log and the command line of a guided run show `(name hidden)` in its place. The vault's
  own error, which quotes the name (`The secret <name> was not found.`), is rewritten the same way
  before it is shown. `manifest.json` keeps the names, as before, so a resume reads the same
  secrets (a name is recorded once its secret was read, and comes back only from a run folder
  restricted to the current user, the point above). `-ShowSecretNames` prints the names, in
  single quotes in a sentence and as the argument itself on a command line, for a run whose
  console is private, and only a name the vault has read in the run: a name the vault could not
  read, or has not read yet, stays `(name hidden)`, in the vault's own error too, since it may be a
  password typed into the wrong parameter. The switch is recorded in the manifest, and a resume
  takes it back only from a run folder restricted to the current user (else one note); it is no
  key of the settings file. An error of a hidden name says which secret failed by its parameter
  (`-RootSecretName: The secret (name hidden) was not found.`). No switch ever prints the value of
  a secret, a passcode or a password. The user names of `-AdminUserSecretName` stay visible. From 0.11.6 to 0.11.8 a name the
  vault could not read was masked as `********` instead.
- **Never written, with two exceptions, both while a child runs.** No password, private key, JWT,
  session cookie, keytab or PFX reaches the audit log, the error log, the console log, the summary,
  a state file, the manifest, a prepared INI, a transcript, a window title or a command-line switch
  of a child. The two exceptions: while an `uagdeploy.ps1` child runs, a launch copy of the INI
  (`deploy/<Name>/<vm>.launch.ini` in the run folder) holds the vCenter password inside `target=`,
  and Omnissa's package keeps the settings of the new appliance in `<name>.cfg`, outside the run
  folder, passwords in clear ("Known limits", below).
  The browser of the SAML sign-ins keeps cookies of its own in its profile folder, as every
  browser does; the next point says where and for how long.
- **The sign-in browser.** The SAML sign-ins use a browser the script starts, on a profile made
  for it. The profile is never a profile of the computer: no bookmark, no saved password and no
  session of the administrator's own browsers is in it. The administrator's own browser, with
  its windows and its tabs, is never touched.
  - **By default, a browser per sign-in** (as before 0.10.4, and again since 0.10.5). Every
    sign-in gets a new, empty profile in a folder of its own under the system's temporary folder;
    the browser is closed and the folder deleted right after the sign-in. Every sign-in asks for
    the password and the second factor. Firefox and Safari always work this way.
  - **`-SharedBrowserProfile`: one browser for the whole run.** The first sign-in takes the
    password and the second factor; the later ones open as tabs of the same window and use the
    session the identity provider already gave. The profile is a folder `uag-saml-run-<random>`
    under the system's temporary folder, restricted to the current user before anything is
    written into it. The browser keeps its cookies there, the session at the identity provider
    among them, until the end of the run. At the end of the run (the normal end, an error,
    Ctrl+C) the script closes the browser and deletes the folder. A folder which cannot be
    deleted is named in one warning.
  - **Why one browser for the run is opt-in.** 0.10.4 made it the default. With it, the local
    port through which the browser is driven stays open for the whole run ("Known limits",
    below). A setting with such a side is asked for by the administrator, not given unasked, so
    since 0.10.5 it needs the switch.
  - **`-BrowserProfileDir <folder>`: one browser for the run, on a folder kept between runs.**
    The folder is never deleted, so what the identity provider remembers in it stays for the next
    run. Before the browser is closed, the cookies of the appliances signed in to in this run are
    deleted from it (since 0.10.5). The profile folder of an installed browser, and every folder
    inside one, is refused: the script never drives the profile a person browses with.
  - `-FreshBrowserProfile` names the default and excludes the two switches above.
  - **The script closes only what it opened.** In the window of the run's browser it closes the
    tabs its own sign-ins opened. A tab open before a sign-in started is left alone (since
    0.10.5; 0.10.4 closed every tab of this window but its own page). At the end of the run it
    closes the browser it started, and no other.
  - The cookies the script itself takes from the browser (the admin session of each appliance and
    its XSRF token) stay in memory, masked in every log, never written.
  - The bell of the console (a sign-in is about to open, or a question waits) goes to the console
    itself, never into a log. `-NoBell` turns it off.
  - The question after a sign-in nobody finished waits 10 minutes for its first key and then lets
    the failure stand (`-SignInAnswerMinutes`; `0` waits with no limit), so a console left alone
    does not stay at an open question without end.
- **The records of a run (since 0.10.3).** Every run folder holds three files for the person who
  reads a run afterwards:
  - `console.log` keeps every line the console showed, with the colors removed. Each line passes
    the mask once more on its way to the file. A question and its typed answer are one line. A
    password prompt is logged as the word `(hidden)`, never as asterisks and never as the entry. A
    typed answer with a colon and, anywhere behind it, an `@` is not logged at all: this is the
    form of a password inside an address, and a password may hold a blank. An answer which is one
    locator keeps its host, with the user information hidden (`https://***@host/...`). The two
    questions of a credential prompt (user name, password) are written only once the password is
    known to the mask, so a password typed by mistake at the question for the user name, and then
    entered as the password, is masked in the file. `-NoConsoleLog` keeps no such file.
  - `errors.log` keeps every failure and warning with its stage, and the stack of an error. It is
    on by default; `-ErrorLog` names another file. An entry raised before the file existed passes
    the mask again when it is written.
  - `summary.txt` keeps one page of plain text: what ran, where each row stands, what failed, the
    command to resume and the parameters of the run. No password and no credential is among the
    parameters: a credential is recorded by its user name, a vault secret as `(name hidden)` (since
    0.11.9; the manifest keeps the name), a table of credentials not at all.

  All three hold what the console shows: host names, addresses, VM names, user names, paths and the
  typed answers of plain questions. None holds a secret the run knows. A dry run writes none of
  them.
- **What `console.log` does not hold.** A child running in a window of its own is not in it: the
  transcript under `deploy/<Name>/` is its record. The error output of a child in this console
  goes straight to the terminal and is not in it either. Nor are the Browse windows, the browser
  of a SAML sign-in and `-Help`.
- **The transcript of a failed child, quoted.** When a child fails in a window of its own, the
  console prints the lines of its transcript naming an error (`Its transcript says:`), and the
  summary repeats them (`Says:`). The transcript is read only after the child has ended and the
  script has scrubbed it of the secrets of the run. Each line passes the mask again, and a locator
  with a user name before its host reads `***@host`. A child still running is never read, and
  neither is a child left running after `-ChildTimeoutMinutes`, in `Deploy` as in `Cycle`: it may
  still write its transcript, and the file is not scrubbed yet.
- **Reviewed before release.** A review by the project itself, not an outside audit, tried to bring a secret into the three
  records, and to make a step of a run skipped or repeated; what it found was fixed before 0.10.3
  was released. The whole tool was reviewed again for 0.11.22 (`CHANGELOG.md`).
- **A results file is no program (since 0.11.22).** `results.csv` carries texts an appliance or
  vCenter returned. A cell starting with `=`, `+`, `-` or `@` gets an apostrophe in front, so a
  spreadsheet shows it and never runs it as a formula.
- **The launch copy.** It is written only into a folder restricted to the current user. When the run
  folder cannot be restricted (a network share), it goes into a private `uag-launchcopy-*` folder
  under the temporary folder, or nothing is written and the child is not started. It is deleted the
  moment the child ends. After an interrupted run, `-Resume` of the run deletes a copy whose child
  has ended; without a resume, the administrator deletes every `*.launch.ini` under the run folder
  by hand. `-OvfToolPrompts` avoids the copy: OVF Tool then asks for the vCenter password in the
  console.
- **Passed to Omnissa's `uagdeploy.ps1` in two ways only:** the `UAG_*` environment variables of the
  child process, and the launch copy. The child's command line holds no value of the run: the
  transcript path and the window title reach it as environment variables too.
- **Masked values stay masked.** The appliance returns `*****` in place of stored secrets; an export
  keeps the mask, and an import into the same appliance keeps the stored secret.
- **The backup before an import is always complete (since 0.11.6).** Before `-Mode Import` changes
  an appliance, the script saves the whole configuration of this appliance under
  `import/<Name>/backup/` in the run folder. This backup is the way back: `-Mode Import -FromRun
  <the import run> -Only <Name> -Apply` puts it on the appliance again. No switch changes what the
  backup holds. `-NoIni`, `-NoCertificates`, `-NoSamlMetadata`, `-SamlSpHostName`, `-Redact` and
  `-AdminUIINI` are switches of an export; given to an import, each is ignored with a note. Until
  0.11.5 the first four still shaped the backup, and three of them left a part of it out. The
  backup holds what an export holds: the masks, the public certificates, no password and no
  private key. It is as sensitive as the run folder it sits in ("Known limits", below).
- **The baseline folder.** Since 0.11.0 `-Mode Export -SaveBaseline` copies the export of each
  appliance into a folder named `baseline` next to the workbook (or `-BaselineFolder`), and a row
  with a blank `IniFile` deploys from it. The folder holds what an export holds: the whole
  configuration of each appliance (host names, addresses, back-end URLs, public certificates), no
  password and no private key. It is meant to be read by every administrator of the fleet, so the
  script does not restrict it to the current user as it restricts a run folder: its protection is
  the protection of the folder it sits in. Whoever can change a baseline decides what the next
  deployment from it configures; keep the folder writable for the administrators of the fleet only.
- **No secret in the workbook.** The workbook holds names, addresses and file names. Since 0.10.8 a
  column headed `[Section] key` sets a key of the INI for its row; a column whose key holds a
  password or a secret (a key ending in `password`, `secret`, `passphrase` or `pwd`, `accessKey`,
  `communityName`), a `target` cell with a password and a `source` URL with a user name stop the
  run before any work. The cell is registered with the mask and is shown nowhere. A password which
  stood in such a cell was still written into a file many people open: change it.
- **A prepared INI holds no secret.** The copy of an INI the script completes for a deployment
  (`deploy/<Name>/<vm>.prepared.ini`) is refused when it would carry a real value under a
  credential-like key (a key ending in `password`, `secret`, `passphrase` or `pwd`, `accessKey`,
  `communityName`). Since 0.10.7 two cases are told apart from it: a value of asterisks is the
  mask of an export and is copied as it is, and a real value in a
  line the package never reads from an INI (`apiServerPassword`, `outboundProxyPassword`,
  `sharedSecret`, `sharedSecret_2`; checked against the 26.09 package) is left empty in the copy,
  with a line in the plan. The INI of the administrator is not changed and still holds the value:
  the dry run warns about it.
- **No private key, ever.** The appliance never returns the private keys of the Internet and Admin
  interface certificates, and the script never asks for them. A rebuilt appliance takes those two
  from the organization's certificate store, by hand.
- **The administrator's own files are checked.** The dry run warns about a password, a secret or an
  access key written into an INI (the value hidden), and refuses to copy such an INI into a prepared
  INI. The INI check names the line and the key, never the value. A URL with a user name or a
  password before its host is refused for `-OvaPath` and `-VCenter`, and hidden
  (`https://***@host/...`) wherever an INI's own `source` is printed.
- **Redaction works from a key list.** `-Redact` replaces the value of every known secret key in the
  exported JSON, INI and side files with `[REDACTED]`, secrets inside nested objects included, and
  hides the user name and password of every URL (since 0.11.22); a read-back difference on a secret key shows both sides masked. Secrets under a key the
  list does not know stay: read a redacted export before it leaves the organization.
- **One credential per vCenter Server.** A run whose INIs name two or more vCenter Servers never
  sends one vCenter credential to all of them unasked: a wrong or planted host in one INI would
  otherwise receive the password. On a console the script asks once per server, before the first
  login. With no console, or with `-NoGuide`, the run stops before any login unless each server is
  named in `-VCenterCredentialByHost`. The table is never recorded: not in the manifest, not in the
  printed command line. A dry run also warns when the user inside an INI's `target=` is not the user
  of the credential for its vCenter.
- **The IdP metadata repair handles public material only.** With `-RepairIdpMetadata`, or a yes at
  its one question, the script re-wraps an identity-provider signing certificate marked CA:TRUE as
  CA:FALSE over the same public key (Unified Access Gateway 26.06 to 26.09.0 drop a CA:TRUE one from
  the admin SAML sign-in; 26.09.1 takes it). The new certificate is signed by a throwaway key created in memory and
  discarded at once. The identity provider's private key is never involved, and no private key
  touches a disk. The script reads and writes certificates and metadata only, and compares the
  public key before and after. The copies live in the run folder (`deploy/<Name>/`,
  `import/<Name>/`, `export/<Name>/`, each named `...-rewrapped.xml`); the administrator's INI, the
  metadata file, the exported files and the identity provider are never changed. A re-wrapped copy
  is an interim measure for 26.06 to 26.09.0: on 26.09.1 and later upload the original metadata, turn
  admin SAML off and on once, prove the sign-in from a second browser and retire the copy.

- **The passwords of the Admin UI users of an INI (since 0.11.8).** An INI may add Admin UI users
  in `[AdminUser]` and `[AdminUserN]` sections. With the 26.09 package the script asks for each
  password once per run (typed twice) or reads it from the vault (`-AdminUserSecretName`, the
  names of the secrets, recorded in the manifest by name only), and hands each child the users of
  its own INI through one environment variable of the child and the stock `-newAdminUserPwd`. The
  passwords are masked in every record and never reach an INI, the run folder, a log or a command
  line of the script. `uagdeploy.ps1` itself writes them, with the rest of the settings JSON, into
  `<name>.cfg` for OVF Tool's `--configFile` while OVF Tool runs ("Known limits", below); the root
  and admin passwords are not in this file but on OVF Tool's command line (`--prop:rootPassword`,
  `--prop:adminPassword`). The script does not change the package; it documents this and deletes
  the `.cfg` after each child. Only the names of the secrets read are recorded; a name whose secret
  was never read is not recorded, and prints as `(name hidden)`.
- **The settings file holds no secret (since 0.11.8).** `uad-settings.json` (or the file
  `-SettingsFile` names) holds paths, numbers and the names of vault secrets. A key naming a
  password, a secret, a token or a credential stops the run, and its value is never printed. The
  manifest records the path of the file, never its content, and a resume reads it again only from
  a run folder restricted to the current user (else the file next to the script). The plan lists
  the values of the file but never the name of a vault secret, and such a name is read only where a
  row needs its secret. Whoever can change the file changes what a later run reads, so it belongs
  where only the administrators can write.

## What the script talks to

- The admin REST API of each appliance (the workbook's `Fqdn` and `Port`, 9443 by default) and its
  health URL. The health URL is `/favicon.ico` on the Internet interface, or what the appliance
  holds in its `healthCheckUrl` setting: a path on the Internet interface, or a full URL. The
  checks of a verification and the way into service of a `Deploy` call a full URL as written.
  Since 0.11.6 every probe of a `Cycle` reads the setting too, and probes each appliance on its own
  Internet address: of a full URL only the path and query, never the host it names. The request to
  a health URL carries no credential of the run. A user name or a password inside the setting is
  never printed or recorded: every line and file of the run shows `https://***@host/...` (since
  0.11.6).
- The vCenter Server named by the INI's `target` or by `-VCenter`: the vSphere Automation API (`/api`,
  or `/rest` on vCenter 6.5 to 6.7) and, for `-RenameOld` only, the vSphere Web Services API (`/sdk`).
  The console lists each vCenter with the user name going to it before the first login. A run naming
  several vCenter Servers sends a credential to each only on the administrator's word for this
  server (a question, or `-VCenterCredentialByHost`).
- The addresses of every INI (`Deploy` and `Cycle`): an ICMP probe and TCP 443 and 9443 connection
  attempts, to find an address already in use. `-NoAddressProbe` turns them off.
- Omnissa's `uagdeploy.ps1` and VMware OVF Tool on the same machine; OVF Tool then talks to vCenter
  and the ESXi hosts. When `-OvaPath` or an INI's `source` is an `http://` or `https://` URL, OVF Tool
  fetches the OVA from it inside the child; the script itself never fetches it.
- The browser on the same machine, for the SAML sign-ins, through its debug port on `127.0.0.1`
  (Chrome, Edge and the Chromium family: by default port 19843, open while a sign-in is in
  progress; with `-SharedBrowserProfile` or `-BrowserProfileDir` a free port chosen for the run,
  open for the whole run) or a WebDriver port on `127.0.0.1` during a sign-in (Firefox, Safari).
  The browser itself talks to the admin interface of each appliance and to the identity
  provider, as it does when a person signs in.

Nothing else: no update check, no telemetry, no cloud service, no AI service. The Customer Experience
Improvement Program of each new appliance is turned off (`-ceipEnabled false`). PowerShell itself is
another matter: `pwsh` sends its own usage data to Microsoft at its start, whatever script it runs,
unless the environment variable `POWERSHELL_TELEMETRY_OPTOUT` is `1`, `true` or `yes` before `pwsh`
starts.

## Known limits

- **A VM with the name of the new one.** Omnissa's `uagdeploy.ps1` starts OVF Tool with
  `--powerOffTarget --overwrite`: a VM of this name in the folder the new VM goes to is powered off
  and deleted. The dry run stops on such a VM, unless `-AllowOverwrite` allows it, `-NoVCenterCheck`
  turns the lookup off, or a failed attempt of the cycle being resumed left it. A VM of the name in another
  folder is reported and kept, on one reading of OVF Tool not yet proven on a live system
  (`docs/NOT-YET-PROVEN.md`, 117-1). Give each new VM a name no other VM in vCenter carries.
- **OVF Tool's command line.** Omnissa's `uagdeploy.ps1` hands the root and admin passwords to OVF
  Tool as `--prop:` arguments and the vCenter password inside the `vi://` locator. While OVF Tool runs,
  another account on the same machine may read them from the process list. The script does not change
  Omnissa's package; it documents the fact. Deploy from a machine no other person uses at the time.
- **The settings file of Omnissa's package, `<name>.cfg`.** While a child runs, `uagdeploy.ps1`
  keeps the whole settings document of the new appliance in this file for OVF Tool, in clear: the
  UEM console password, the RADIUS shared secrets, the passwords of the extra Admin UI users, and
  the private keys of the PEM files the INI names. It stands in the `Omnissa` folder of the roaming
  application data of the user on Windows, and in `/tmp/Omnissa` on macOS and Linux, where the
  package makes a folder every account of the computer can read. Since 0.11.22 the script makes
  this folder before each child, with rights for the current user alone, and closes a folder of the
  user's own which others could read. A folder with another owner, or a link, it cannot close: it
  warns and goes on, so the administrator has the folder removed first, or deploys from a computer
  nobody else signs in to. A folder of another user this user cannot write into stops the run before
  anything is done. The script deletes the file after each child, and since 0.11.22 when Ctrl+C or an
  error ends the run with its child. After a script killed outright, or a child left running, it
  stays: the `-Resume` of a `Cycle` deletes it once the child has ended; after a `Deploy` the administrator
  deletes it by hand.
- **What an appliance says is data, never a place to connect to (since 0.11.22).** The script reads
  settings, names and messages from the appliances it manages, and one of them may have been taken
  over. An export leaves the keys which say where vSphere creates a VM empty (the vCenter target, the
  OVA, the datastore, the networks), whatever the appliance reported there, with a warning, and no
  row is deployed from an export which holds one: the vCenter credential goes to the hosts the
  administrator named. Control characters and escape sequences in such a text are dropped before it
  reaches the console, `errors.log` or `run.log`, so it cannot erase or fake a line. The settings of
  an export themselves (URLs, certificates, identity providers) are taken into a new appliance as
  they are: read the export of an appliance under suspicion before anything is built from it.
- **The vCenter certificate is not verified by default.** The script's vCenter calls and OVF Tool
  accept any certificate, since most vCenter Servers present one the deploying machine does not trust.
  An impostor answering under the vCenter name could then receive the vCenter credential.
  `-VerifyVCenterCertificate` verifies both; it is the setting for production.
- **The appliance certificates.** `-SkipCertificateCheck` turns the check of the appliances'
  certificates off, as a fresh appliance presents a self-signed admin certificate. It is meant for the
  first runs against new appliances, not as a standing setting.
- **The sign-in browser and its debug port.** Chrome, Edge and the other Chromium-family browsers
  are driven through a debug port on `127.0.0.1`, which asks for no sign-in of its own. Any
  program on the same computer, under any account, which finds the port while it is open can
  drive this browser and read its cookies: the session at the identity provider, and the admin
  sessions of the appliances signed in to so far. How long the port is open depends on how the
  run signs in:
  - By default, a browser per sign-in: port 19843, open only while a sign-in is in progress,
    with nothing open between two sign-ins.
  - With `-SharedBrowserProfile` or `-BrowserProfileDir`, one browser for the run: a free port
    chosen for the run, open for as long as the browser of the run, the whole run.

  On an administrator's own workstation the second case adds nothing a program running as this
  user could not do already. On a computer several people sign in to (a jump host, a terminal
  server) it does: leave both switches out there. The script does not detect such a computer.
  Firefox and Safari use a WebDriver port on `127.0.0.1` during each sign-in.
- **A run killed outright leaves its browser behind.** When the process of a run is ended from
  outside (its console window closed, the process stopped), the script cannot clean up: a
  browser window open at this moment stays open, with its port, and its profile folder stays.
  With `-SharedBrowserProfile` this is the browser of the run and its folder `uag-saml-run-*`
  under the temporary folder; by default it is the browser of a sign-in in progress and its
  folder `uag-cdp-*`. The administrator closes the window and deletes the folder. A later run
  with `-SharedBrowserProfile` deletes `uag-saml-run-*` folders once they are 12 hours old, and
  leaves alone a folder whose browser is still open. With `-BrowserProfileDir`, the next run
  picks up a browser left open on the kept folder and signs in through it.
- **A kept profile folder holds the identity provider's cookies at rest.** With
  `-BrowserProfileDir` the folder outlives the run, with what the browser wrote into it. Since
  0.10.5 the script deletes the cookies of the appliances signed in to in the run (their admin
  sessions and XSRF cookies) from the browser before it closes it. What the identity provider
  keeps stays, as the purpose of the switch: what it remembers (a remembered device, a
  remembered second factor) and, while it lives, its session. Whoever can read the folder can
  use them, as with a browser left signed in at the identity provider. Three limits: the
  deletion is a best effort, and a browser which does not answer in time keeps the cookies with
  no warning; a run killed outright deletes nothing; and a folder last used by 0.10.4 still
  holds the admin sessions of its appliances for as long as each lives. A folder made by the
  script is restricted to the current user. A folder already there is taken only when it is
  empty or an earlier run of this script made it; any other folder with files in it is refused,
  so the profile of a person's own browser cannot be named by mistake, under any name or through
  any link. Keep it in the home folder, on a local disk, and delete it when it is no longer
  wanted.
- **`-SkipCertificateCheck` reaches the browser too.** The browser is then started with
  `--ignore-certificate-errors`, as before 0.10.4, and accepts any certificate for every site in
  it, the identity provider included. A machine answering under the name of the identity
  provider would not be noticed by the browser.
- **Not yet proven.** One browser for the run (`-SharedBrowserProfile`, `-BrowserProfileDir`) has
  run with Chrome on Linux against stand-ins only: not on Windows or macOS, not with Edge, and
  not against a real identity provider. Whether an identity provider lets the later sign-ins
  through without a prompt is its own policy.
- **The cookies of one SAML appliance on another.** With certificate checks on, the session cookies
  of the first appliance of an `IdpGroup` are tried on the other appliances of the group. Under
  `-SkipCertificateCheck` they never are: each appliance gets its own browser login.
- **The run folder is sensitive.** An export holds the whole configuration of an appliance: host
  names, addresses, back-end URLs, public certificates and SAML metadata: a map of the estate. The
  appliance masks its passwords and shared secrets as `*****` in every export the authors have seen,
  and never returns a private key. A secret under a key it does not mask, or typed where it expects
  none (a header value, a URL), is in the export as typed: read an export before it leaves the
  organization, one made with `-Redact` too. While a child runs, its launch copy (above) holds the
  vCenter password. A run folder on a network
  share keeps the share's permissions; the script cannot restrict it there. It is input to a resume
  too: whoever can write it decides what the resume deploys and where its credentials go ("What
  else a resume takes from its run folder", above). Since 0.10.3 the same
  holds for `console.log`, `errors.log` and `summary.txt` in it: the secrets masked, and the host names, the
  user names and the addresses of the run in plain words.
- **A secret typed where it does not belong.** The mask knows the secrets the run was given. A
  password pasted by mistake as the answer of a plain question (a path, a name) is not one of
  them, and `console.log` keeps the answer as typed. When this has happened, delete the file and
  change the password. A password typed at the question for the user name of a credential prompt
  is masked in `console.log` once the prompt is completed with this password, but it stood on the
  screen in clear: change it all the same. A prompt given up after such a slip (Enter at the
  password, or the run stopped) writes none of its answers to the file, only one line saying so.
- **The resume command and a secret in a path.** The mask replaces a secret wherever its text
  appears. A run folder whose path holds the very text of a password of the run is printed with
  this part masked, in the command to resume too; the command is then typed with the true path.
- **A child's own files.** The mask covers what passes through the script. The transcript and the
  package log of a child are scrubbed once the child has ended. A run stopped while a child still
  runs in its window cannot do so: the console then names the files. After a stopped `Cycle`, the
  `-Resume` of the run scrubs them once the window has ended; after a stopped `Deploy` the
  administrator does, by hand.

## Hardening, in order of value

1. Run the script from a dedicated administration machine or jump host on the management network,
   with no other user signed in.
2. Keep the admin interface of every appliance (port 9443) reachable from the management network
   only, never from the Internet.
3. Use `-VerifyVCenterCertificate` in production, after installing the root certificate of vCenter's
   certificate authority in the machine's trust store.
4. Give the vCenter account the least privileges of the guide's section 7.3, and use a dedicated
   account for the tool.
5. Take every credential out of the INI files; the prompts, `-UemPassword` and a SecretManagement
   vault replace them. Rotate any secret found in an INI which was shared.
6. Restrict access to the INI folder and to the output folder (`-OutputRoot`), and delete old run
   folders as the organization's retention rules say. Keep the run folders on a local disk of the
   computer which runs the script, never on a share, and leave each as the script made it,
   restricted to the current user: only then does a resume take the names of the vault secrets
   (since 0.11.6) and the programs and places of its run (since 0.11.22) back without a question.
7. Check the package before use: compare the SHA-256 of the zip (`Get-FileHash -Algorithm SHA256
   <zip>`) with the value on the release page of the tool's repository, or with the one its sender
   gives through a second channel. `SHA256SUMS.txt` then finds a damaged or missing file of the
   unzipped folder; it travels with the files, so it proves nothing on where they come from, and it
   does not see a file added to them (guide, section 15.6). On Windows, an organization which signs scripts signs `UAG-Automated-Deploy.ps1`
   with its own code-signing certificate and runs it under the `AllSigned` execution policy. The
   script starts Omnissa's `uagdeploy.ps1` in a PowerShell process of its own, with
   `-ExecutionPolicy Bypass` and an encoded command which holds no password. A policy set through
   Group Policy wins over it, so where `AllSigned` is enforced this way Omnissa's two files need a
   signature too. Endpoint protection may ask about such a process.
8. Keep Omnissa's `uagdeploy` package as Omnissa ships it, from Omnissa's download site, and current.
9. Keep an audit log (`-AuditLog <folder>`, the same folder for every run; it is written only when
   the parameter is given) and read it after each run.
10. After an interrupted `Deploy` or `Cycle`, resume the run (it deletes the launch copies whose child
    has ended), or delete every `*.launch.ini` under its run folder by hand, and look for a
    `<name>.cfg` left in the `Omnissa` folder ("Known limits", above).
11. For a fleet in several vCenter Servers, give each server its own account in
    `-VCenterCredentialByHost`, so a password stolen at one site opens nothing at the other.
12. Treat a re-wrapped copy of IdP metadata as temporary. Once an appliance runs 26.09.1 or later,
    upload the original metadata, turn admin SAML off and on once, prove the sign-in from a second
    browser, retire the copy and stop using `-RepairIdpMetadata`.
13. Read `summary.txt` before attaching it to a ticket or sending it to a colleague. It holds no
    secret, and it names the appliances, the vCenter user and the folders of the run. Replace the
    names which must stay private. The same holds for `console.log` and `errors.log`.
14. On a machine several people sign in to, run the rows with `AuthMode SAML` with the default:
    no `-SharedBrowserProfile` and no `-BrowserProfileDir`, so no browser and no debug port stays
    open between two sign-ins. Keep the two switches for a machine nobody else is signed in to.
15. Keep a `-BrowserProfileDir` folder in the administrator's home folder, never on a share, and
    delete it when it is no longer wanted. After a run ended from outside, close the browser
    window it left and delete `uag-saml-run-*` (or `uag-cdp-*`) under the temporary folder.
16. After a `Deploy` or a `Cycle`, apply again every security workaround the old appliance
    carried from its console: a new appliance holds what its OVA holds, and the script cannot see
    such a workaround (guide, section 12).
