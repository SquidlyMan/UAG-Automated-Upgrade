# Changelog

`UAG-Automated-Deploy.ps1` has its own version line (`$script:Version` in `src/parts/uad-head.ps1`).
Dates are the dates of the release. Every user-visible change gets a line here. An entry with no
release on the releases page describes an earlier version with no download here.

## UAG-Automated-Deploy.ps1 0.11.23 (2026-12-23)

The credits. Nothing a run does is changed, and there is no new parameter.

- **The credits** name the testing Chad Ingram did, next to the parts taken from UAG-Replace, and
  thank everyone who tested the tool and sent feedback: on the ABOUT page of `-Help`, in the README
  and in section 16 of the guide.

## UAG-Automated-Deploy.ps1 0.11.22 (2026-12-22)

The findings of a review of the whole tool, and a download which holds what a run needs, with the
full documentation, and nothing else. No new parameter. Nothing of it has run on a live system yet.

**A run:**

- **A cut-over side by side whose sign-in to the old appliance fails** no longer reads done while
  the old one serves: the row reads failed at `cutover`, and a `-Resume` signs in again and
  finishes it. Its health URL decides: 503, it is out of the pool already and the cut-over is done;
  no answer in three reads, it is taken as powered off, with a warning.
- **Two names giving one file name** (`uag/1` and `uag_1`) are refused in the plan: the two rows
  shared one state file and one folder.
- **The address check of a cycle side by side** compares every address of the new appliance with
  every address of the old one, IPv4 and IPv6, across interfaces. Two rows with one IPv6 address are
  refused.
- **An empty state file is an error**, never "not started". State files are written whole (a
  temporary file, then a rename), so a full disk leaves the record of before and an error.
- **Waits and durations** no longer change with daylight saving time.
- **A browser slow to start for a SAML sign-in** has 60 seconds to answer, not 20. On a busy or freshly
  started computer the first sign-in failed with `Browser CDP did not start within 20 s`.
- **A resume trusts its run folder less.** From a run folder which is not restricted to the current
  user (a share, a link, other accounts) the values its manifest names for the workbook, `-FromRun`,
  `-JsonFolder`, `-UagDeployScript`, `-OvfToolPath`, `-Browser` (a path), `-BrowserProfileDir`,
  `-VCenter`, `-SkipCertificateCheck`, `-AuditLog` and `-ErrorLog` are shown on a console and taken
  after one whole word `yes`; with nobody to ask they are given again on the command line, and the
  resume stops when it cannot do without one. A warning says whoever can write the folder decides what the resume
  deploys and where its credentials go. Run folders belong on a local disk of the computer which
  runs the script.
- **A resume takes the workbook of its run**, never the one of the settings file. A resume of a
  `Verify` refuses another `-InService` or `-ExpectRelease` than its run had.
- **macOS and Linux: `/tmp/Omnissa`**, where Omnissa's package writes its settings file with
  passwords in clear, is made before each child for the current user alone, or closed when it is the
  user's own; a folder with another owner, or a link, draws a warning, and one this user cannot
  write into stops a `Deploy` or `Cycle` before anything is done.
- **Ctrl+C while a child runs in the console of the script** left the settings file of Omnissa's
  package and a transcript with passwords behind. Both are cleaned now, and the row reads failed at
  `deploy`.
- **An appliance no longer has a say in where its replacement goes.** An export leaves the keys of
  `[General]` naming the vCenter target, the OVA, the datastore, the folder and the networks empty,
  whatever the appliance reports, and a row is not deployed from an export which holds one.
- **Control characters and escape sequences** in a text of an appliance, a vCenter Server or a file
  no longer reach the console, `errors.log` or `run.log`.
- **A `Deploy` or `Cycle` without `-SkipCertificateCheck`** warns for each INI naming no certificate
  for the Admin interface: the new appliance comes up with a self-signed one, which is then refused.
- **`results.csv`:** a cell starting with `=`, `+`, `-` or `@` has an apostrophe in front, so a
  spreadsheet never runs it as a formula.
- **An import** reports a setting the appliance held before and the file lacks as kept from before
  the import, and counts it as a difference (a note in a cycle, whose target is new); reports an
  import stopped during its PUT as in progress, with its backup named; warns when `spEntityId` or
  `signAuthNRequestWithAdminCert` change; and refuses a file when neither side has any of
  `uagName`, `ip0` and `ip1` to compare (`-AllowCrossAppliance` lifts it). The identity match takes
  `ip2` in, when both sides hold one. It stops, with nothing sent, when its backup could not read a
  part it would overwrite, and it refuses a redacted export by its run folder or by the file.
- **A cycle whose import needs a part the export could not read** (an authentication method, the
  `ssh*` settings), or whose old VM OVF Tool deletes, stops the row before anything is changed.
- **An export** carries the OS compliance mode (`dsComplianceOS`) into the deployable INI and writes
  `ipMode2` and the IPv6 prefix keys as the module reads them. It warns about advanced features
  switched on, which it does not carry. `-SaveBaseline` keeps the baseline
  before when a part of the export could not be read, and names the part. The warnings of an export
  reach `errors.log`. `-Redact` covers secrets inside nested objects, hides the user name and
  password of every URL and marks each JSON file. A baseline is never saved over, or deployed as,
  the one of another row.
- **The dry run** refuses an `ipModeN` the module does not know, an IPv6 address with no
  `v6ipprefixN`, an IPv4 address with no `netmaskN`, a static mode with no address, and `dsComplianceOS=true` with other values of
  `passwordPolicyMinLen` and `passwordPolicyMinClass` than the module takes; it warns about a
  `[General] quiesceMode` other than `true` or `false`.
- **An INI naming all three networks** passes whatever its `deploymentOption`, as Omnissa's guide
  writes it. The dry run took the name of a network for a network adapter.
- **The workbook:** a selected row with a filled cell and a blank `Fqdn` is an error; one with a
  blank `IniFile` too was dropped without a word. A `.csv` not saved as UTF-8 draws a warning when a
  letter in it cannot be read. In a `.csv` the line numbers count empty lines and blanks around a header are
  removed. An `.xlsx` workbook without the ImportExcel module gives the documented error.
- **The guided run** keeps the INI folder typed.
- **Messages.** A missing `HOME`, a log path or an output folder which cannot be written, and a JWT
  sign-in sent to the SAML login page (set `AuthMode SAML` for the row) say what to do.
  `-IniFolder` is ignored in a mode which reads no INI.

**The companion tools:**

- **`Get-UAGServerCertificate.ps1` 1.09** never follows a redirect of an appliance: before, the
  address it named received the session, and in an update the certificate with its private key. Its
  deployable INI holds the OS compliance mode, the mode of a third NIC and IPv6 prefixes under the
  names the module reads. It ran live on UAG 26.09.1 (report, backups, export, quiesce); an update
  of a certificate with this version, a redirect from a real appliance and the three INI values on
  an appliance using them are proven offline only.
- **`Repair-UagIdpMetadata.ps1` 1.04** closes with the way back to the original metadata on UAG
  26.09.1; its code is unchanged. The note this script prints on a re-wrapped copy says the same.

**The documents:**

- **What has run live and what has not** is said where a reader works from it: the cycle side by
  side, `-RenameOld`, `-DrainSeconds`, a deployment from an export, override columns, the settings
  file, `-Pick`, vault names, extra Admin UI users and the import into another appliance are marked
  not yet proven, and `NOT-YET-PROVEN.md` lists them in a table of their own.
- **The README** is written for somebody who meets the tool for the first time: what it does, what it
  needs, the install, a first run which only reads, the workbook, one command per task, what protects
  the fleet, and a table leading into the guide. It held the notes of thirty earlier versions before
  the first command. The version history is in this file and at the end of the guide.
- **The guide opens with the first run.** The list of what changed since 0.9.0 moved from section 1.2
  to section 17, and the words of the guide from 1.3 to 1.2. `tests/UAD.Docs.Tests.ps1` checks every
  link and command of the README and every section number the documents name.
- **From an export to a deployment INI** (section 4.2) has a step for the two interface certificates:
  an export never holds their private keys, so the PFX files are named in the INI, or the new
  appliance goes into service with self-signed certificates.
- **The guide** says since 0.11.17 nothing is re-wrapped or refused for UAG 26.09.1 (sections 10.1
  and 12 still said the opposite in two places); section 17 goes on to 0.11.22; the check of a
  download says what it proves and what it does not, with a command naming files which do not
  belong (section 15.6); the troubleshooting tables quote the lines of a timed-out child and of
  `-OldVmSuffix` as the script prints them, and hold the new messages.
- **The Word and PDF guide** cut long command lines at the right edge of the page. The code is set
  smaller, and the build stops when a line of code is wider than the page or does not read back
  whole from the PDF.
- **The security page** names the settings file of Omnissa's package, what a run folder decides for
  its resume, and the usage data PowerShell itself sends. It says plainly when OVF Tool deletes a VM
  with the name of the new one, which secrets an export may still hold, and how the script starts
  Omnissa's package on a computer which enforces signed scripts.
- **The README and the guide** say no appliance has started from the INI of an export on a live
  system yet, and an import restarts the edge services. The troubleshooting row on an import which
  read back with differences told every cycle to run the import again with `-Mode Import`: side by
  side this writes to the old appliance, so it is for the cycle in place alone.

**The download:**

- **Download ZIP gives the package alone.** **Code**, then **Download ZIP** gave the whole
  repository: the tests, the source of the script, the build tools and the companion tools beside
  the package. A `.gitattributes` file now leaves everything out of the archives GitHub makes but
  the eleven files of the package: the script, `README.md`, the guide (Markdown and PDF), the
  workbook template (`.xlsx` and `.csv`), `SECURITY.md`, `CHANGELOG.md`, `LICENSE`,
  `NOT-YET-PROVEN.md` and `SHA256SUMS.txt`. The same holds for the source
  archives of a release. A file added to the repository later stays out until it is let in by name.
- **The Word form of the guide is on the GitHub page only.** `Getting-Started.docx` is not part of
  a download; the PDF and the Markdown hold the same text.
- **The zip of a release holds the same eleven files.** It carried the offline tests too.
  `tools/New-UagPackage.ps1 -IncludeTests` still builds a folder with them.
- **`NOT-YET-PROVEN.md` stands next to the script.** It was in a folder `docs/` of its own, so a
  download is one flat folder now; the messages of the script and the guide name it there.
- **`PACKAGE.txt` is gone.** It repeated the version and the file list, which the script and
  `SHA256SUMS.txt` hold.
- **`SHA256SUMS.txt` names the files of a download**, so every line can be checked in one;
  `.github/SHA256SUMS-source.txt` has the hash of every other file of the repository.
- **The guide and the README** say where the tests, the source and the companion tools are (a clone
  of the repository). Step 5 of the short path and section 3.4 check the files of a download with
  one command, where they ran the tests; Pester is needed for the tests alone.
- **CI:** the second Linux pass over the tests, the one with the network probe, is a job of its own
  beside the first, and a release needs all four checks green.

**Behavior an unchanged command line can notice:** rows, INIs and imports refused which passed
before (the points on the dry run, the workbook and the import); `ImportedWithDifferences` for an
import which kept settings of the appliance; a cycle row failed at `cutover` where it read done; a
question, or a stop, on a resume from a run folder others can write to; new warnings; the
apostrophe in `results.csv`. The guide's section 17 says what to do about each.

## UAG-Automated-Deploy.ps1 0.11.21 (2026-12-21)

A download of the public repository holds everything needed to get started, in the layout of the
package. Nothing a run does is changed.

- **The package at the root of the public repository.** The guide (`GETTING-STARTED.md`,
  `Getting-Started.docx`, `Getting-Started.pdf`), the workbook template (`uags-template.xlsx`,
  `uags-template.csv`), the customer `README.md` and `SECURITY.md` stand next to the script, as in a
  package, where they stood under `package/`. **Code**, then **Download ZIP** gives the package
  folder the guide describes, plus the source of the script, the build tools and the companion
  tools. `PACKAGE.txt` and `SHA256SUMS.txt` stand at the root too, the hash of every file.
- **One README and one security page.** The customer README gains where to get the tool (the zip
  of a release, or the download of the repository), the companion tools and the pointer to
  `CONTRIBUTING.md`; the security page names what a report covers and which vendor takes the rest.
- **The guide:** section 1.1, step 2, gets the package from GitHub (a release or the download of
  the repository); section 2.1 names both; section 15.6 checks every line of `SHA256SUMS.txt` with
  one command and says why a git clone with line ending conversion is no place for the check.
- **The documentation of every parameter is a test.** `tests/UAD.Docs.Tests.ps1` fails when a
  parameter has no entry on the PARAMETERS page of `-Help` or no row in the parameter reference of
  the guide, when a mode is missing from the table of section 1, or a workbook column from the guide
  or the README sheet of the template.
- **The build tools** (`tools/New-UagPackage.ps1`, `tools/New-UagReadmeDocs.py`) find the customer
  files under `package/` or at the root, so the zip of a release is built from the public tree.
- **Releases are made by a workflow.** `.github/workflows/release.yml` runs once CI has passed on
  `main` for a release commit: it checks `SHA256SUMS.txt` against the tree, builds the zip with
  `tools/New-UagPackage.ps1`, tags `v<version>`, publishes the GitHub release with the zip and its
  `.sha256` (the notes taken from this file) and deletes the merged release branches.
- **Behavior an unchanged command line can notice:** the version line.

## UAG-Automated-Deploy.ps1 0.11.20 (2026-12-20)

The run folder check on Windows, and the CI green on Linux, Windows and macOS.

- **Windows: a run folder restricted to the current user reads as restricted.** The script
  restricted a run folder with `icacls /inheritance:r /grant:r`, and on a Windows runner of the CI
  the folder kept the entries of the system and the Administrators group, so the check of a resume
  called every run folder not restricted: a resume on Windows took no vault secret name, no
  `-ShowSecretNames` and no settings file back from its manifest, and asked again (safe, but the
  feature did nothing). The folder now gets one access list, protected from the folder above, with
  one entry for the current user. The same function restricts the launch copy folder and the
  profile folder of a shared browser.
- **macOS: the command line of a guided run names the script as `./UAG-Automated-Deploy.ps1`**
  when it is started from its own folder reached through a link: the comparison of the two
  folders follows links (the temporary folders of macOS sit behind `/var`, a link to
  `/private/var`).
- **The companion IdP metadata repair tool at 1.03:** its help says the re-wrap is an interim
  measure for 26.06 to 26.09.0, and on 26.09.1 (UAG-14582) the original metadata goes back. Its
  code is unchanged.
- **The tests** pass on a Windows checkout with CRLF line endings, with Windows path separators,
  with the platform notes of each system and with long temporary paths and host names.
- **Behavior an unchanged command line can notice:** on Windows, a resume takes the names of its
  vault secrets, `-ShowSecretNames` and its settings file back and prints no note about the run
  folder; on macOS, the repeat line of a guided run; the version line.

## UAG-Automated-Deploy.ps1 0.11.19 (2026-12-20)

The companion tool `companions/Repair-UagIdpMetadata.ps1` at version 1.03: its help says how an
appliance on 26.09.1 or later (UAG-14582) goes back to the original metadata. Nothing a run does is
changed.

## UAG-Automated-Deploy.ps1 0.11.18 (2026-12-20)

The first version with an entry here. The script was built and used before; its earlier builds are
summarized in section 17 of the guide (`GETTING-STARTED.md`, "Coming from an earlier version").
What this version holds:

- **One script for the upgrade cycle of a fleet of Unified Access Gateway appliances**, driven by
  one workbook (`.xlsx` or `.csv`): `-Mode Export` saves each appliance (the settings JSON, a
  deployable INI with its side files, the public certificates, the SAML metadata, the Admin UI
  INI), `-Mode Verify` runs seven REST checks per appliance, `-Mode Deploy` runs Omnissa's own
  `uagdeploy.ps1` once per row after a dry run and verifies each new appliance, `-Mode Import`
  puts a saved configuration back after a full backup with a read-back of every section, and
  `-Mode Cycle` replaces each appliance side by side or in place, blocks of rows one after the
  other, with the cut-over by quiesce.
- **Safety:** every mode which changes anything is a dry run until `-Apply` and a typed
  confirmation; a cycle never hands OVF Tool the name of a VM the run keeps; the old VM of an
  in-place cycle stays powered off as the rollback and is never deleted by the script (with
  `-AllowOverwrite` OVF Tool replaces it); a resume (`-Resume`) skips what is done and checks the
  live state before each step.
- **Credentials:** one question per distinct credential, an optional SecretManagement vault, the
  local admin or a browser sign-in (`AuthMode SAML`) per appliance; no password in a log, a
  record, a window title or a command line of the script, and the names of vault secrets hidden by
  default. Omnissa's own `uagdeploy.ps1` places the root, admin and vCenter passwords on the
  command line of OVF Tool (`SECURITY.md`).
- **Records:** a run folder per run with a state file per appliance, `results.csv`,
  `results.json`, `summary.txt`, `console.log` and `errors.log`.
- **The guide** (`GETTING-STARTED.md`, with Word and PDF forms), the customer README and security
  page, and `NOT-YET-PROVEN.md`, the readings of OVF Tool, the
  deployment package and the vSphere API no run on a real system has confirmed yet, each with what
  would prove it.
- **Two companion tools** under `companions/`, the source of the code lifted by copy into the
  script: the UAG Certificate Manager (`Get-UAGServerCertificate.ps1`) and the IdP metadata repair
  tool (`Repair-UagIdpMetadata.ps1`).
- **An offline test suite** under `tests/` (Pester 5): stubs for every web call, a stand-in
  deployment package and a stand-in vCenter; no test contacts an appliance, a tenant, an identity
  provider or vCenter.

- **Credits:** author Dean Flaming; contributors Nguyen Kim (the original scripts the suite grew
  from), Chad Ingram (placement discovery, `-RenameOld` and the vCenter 6.x support, taken from his
  UAG-Replace) and Graeme Gordon (the ideas behind the settings file, `-Pick` and the passwords of
  the extra Admin UI users, from his BulkDeployUAG; ideas only, no code was copied).

Known defects of the appliance are named by the ids of Omnissa's release notes (UAG-14474 for the
quoted INI values of an Admin UI export, UAG-14582 for the CA:TRUE signing certificate of the admin
SAML provider).
