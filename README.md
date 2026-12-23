# UAG Automated Deployment Tool

Upgrade a fleet of Omnissa Unified Access Gateway (UAG) appliances with one workbook and one
PowerShell script.

`UAG-Automated-Deploy.ps1` saves the running appliances, deploys their replacements with Omnissa's
own `uagdeploy.ps1`, checks each new appliance through its REST API, puts the saved settings back
and moves the traffic. Every change starts as a dry run, an interrupted run can be resumed, and the
main passwords are asked for once per run.

**Version 0.11.23** (2026-12-23) | PowerShell 7.3 or later | Windows, macOS and Linux |
[MIT License](LICENSE) | [What changed](CHANGELOG.md)

> **Unsupported community tool.** This is not an Omnissa product, and no Omnissa support agreement
> covers it. It is provided "as is". Try it in a lab, on an appliance nobody depends on, before any
> production use.

## Start here

| Goal | Where |
|---|---|
| See what the tool does | [What it does](#what-it-does) |
| Try it safely, reading only | [Install](#install), then [First run](#first-run-reading-only) |
| Deploy a new appliance or upgrade a fleet | [Common tasks](#common-tasks) |
| Be walked through everything, step by step | [The guide, section 1.1](GETTING-STARTED.md#11-the-short-path-a-first-run-step-by-step) |
| Find the upgrade which fits a setup | [The guide, section 6](GETTING-STARTED.md#6-use-cases-which-setup-calls-for-which-run) |
| Fix an error | [The guide, section 13](GETTING-STARTED.md#13-troubleshooting) |

## What it does

```text
  uags.xlsx                      one row per appliance
      |
      v
  Export --> Deploy --> Verify --> Import --> Verify --> into service
  save the   create     seven      put the    check      the traffic
  running    the new    checks     settings   again      moves
  appliance  VM                    back

  Cycle runs all of it, appliance by appliance.
```

Each step is also a mode of its own:

| Mode | What it does | Changes anything? |
|---|---|---|
| `Export` | Saves what an appliance gives back: its settings, a deployable INI, its public certificates and its SAML metadata. | No |
| `Verify` | Runs seven checks: the VM, the REST API, the release, the edge services, the quiesce mode, the health URL, and the settings key by key. | No |
| `Import` | Puts a saved configuration back, one appliance at a time, with a backup before and a comparison after. | Yes, with `-Apply` |
| `Deploy` | Runs `uagdeploy.ps1` once per new appliance, after a dry run which catches the mistakes known to break a deployment. Then it verifies the result. | Creates VMs, with `-Apply` |
| `Cycle` | Replaces each appliance from start to end: export, deploy, verify, import (with `-ImportAfterDeploy`), verify again, into service. | Yes, with `-Apply` |

## What is needed

| Item | For | Where it comes from |
|---|---|---|
| PowerShell 7.3 or later (`pwsh`), not the Windows PowerShell 5.1 built into Windows | Everything | [PowerShell releases](https://github.com/PowerShell/PowerShell/releases) |
| The ImportExcel module | A workbook saved as `.xlsx` (a `.csv` needs none) | `Install-Module ImportExcel -Scope CurrentUser` |
| TCP 9443 to the management interface of each appliance | Everything | The network team |
| TCP 443 to the Internet interface of each appliance, and to vCenter | `Verify`, `Deploy`, `Cycle` | The network team |
| The UAG local admin, or a browser sign-in when admin SAML is on | Everything | The UAG administrator |
| Omnissa's deployment package (`uagdeploy.ps1` with `uagdeploy.psm1`) and the UAG OVA, both of the same release | `Deploy`, `Cycle` | The Omnissa download page of Unified Access Gateway |
| OVF Tool, installed [where `uagdeploy.ps1` looks for it](GETTING-STARTED.md#35-ovf-tool-where-uagdeployps1-looks-for-it) | `Deploy`, `Cycle` | Broadcom's developer downloads |
| A vCenter account which can deploy an OVF, on vCenter 7 or 8 | `Deploy`, `Cycle` | The vSphere team ([the rights it needs](GETTING-STARTED.md#73-what-the-vcenter-account-needs)) |

The [full checklist](GETTING-STARTED.md#2-the-checklist-before-the-first-run) adds the certificates,
the INI files and who usually has each item.

## Install

1. **Download it.** On the [GitHub page](https://github.com/SquidlyMan/UAG-Automated-Upgrade):
   **Code**, then **Download ZIP**. The zip of a
   [release](https://github.com/SquidlyMan/UAG-Automated-Upgrade/releases) holds the same files,
   with its SHA-256 next to it.

2. **Unzip it and go to its folder,** at a PowerShell 7 prompt (`pwsh`):

   ```powershell
   Expand-Archive ~/Downloads/UAG-Automated-Upgrade-main.zip -DestinationPath $HOME
   Set-Location ~/UAG-Automated-Upgrade-main
   ```

   Safari unzips a download by itself: move the folder from Downloads instead. The zip of a release
   unzips to `UAG-Automated-Deploy-<version>`.

3. **On Windows, unblock the files once:**

   ```powershell
   Get-ChildItem -Recurse | Unblock-File
   ```

4. **Install the Excel module and open the help:**

   ```powershell
   Install-Module ImportExcel -Scope CurrentUser
   ./UAG-Automated-Deploy.ps1 -Help
   ```

When PowerShell refuses to run the script, `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` is
the usual remedy. The guide shows how to
[check the download](GETTING-STARTED.md#34-the-self-check) against `SHA256SUMS.txt`.

## First run, reading only

This run saves the settings of one appliance and changes nothing on it.

1. **Make the workbook:**

   ```powershell
   Copy-Item ./uags-template.xlsx ./uags.xlsx
   ```

2. **Fill it in.** Open `uags.xlsx`, keep the header row, and replace the example rows with one
   appliance. Three cells are enough:

   | Fqdn | Name | Enabled |
   |---|---|---|
   | `uag1-adm.example.test` | `UAG1` | `Y` |

   `Fqdn` is the name of the **management** interface, the one answering on port 9443. When the
   admin sign-in goes through an identity provider, write `SAML` in the `AuthMode` column too.

3. **Export it:**

   ```powershell
   ./UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx
   ```

   The script asks for the UAG local admin once, or opens a browser for a `SAML` row. A certificate
   error means this computer does not trust the certificate of the admin interface (self-signed, or
   from a private authority). On a trusted management network, add `-SkipCertificateCheck`.

4. **Read the result.** The run made a folder of its own under `~/UAG-Automation/runs/`. Start
   with its `summary.txt`:

   ```powershell
   $run = Get-ChildItem ~/UAG-Automation/runs | Sort-Object Name | Select-Object -Last 1
   Get-Content "$($run.FullName)/summary.txt"
   ```

The saved settings are in the `export` folder next to it: the record of the appliance, and what an
import puts back.

**Next:** the same workbook with every appliance in it, then [a first
deployment](GETTING-STARTED.md#11-the-short-path-a-first-run-step-by-step) of one new appliance
which replaces nothing.

## The workbook

One row describes one appliance. These columns cover most fleets:

| Column | Meaning |
|---|---|
| `Fqdn` | Required. The management name or address of the appliance. |
| `Name` | Required. A label for the row, best the name of its VM in vCenter. |
| `Enabled` | Required. `Y` runs the row, `N` or blank leaves it out. |
| `AuthMode` | `SAML` when the admin sign-in goes through an identity provider. Blank: the local admin. |
| `IniFile` | The deployment INI of the new appliance. |
| `NewName` | The VM name of the new appliance, for example `UAG1-2609`. |
| `VmName` | The name of the old VM in vCenter, when it differs from `Name`. |
| `Pair` | Names a block: a cycle replaces its rows together. In place, two appliances behind one load balancer **never** share a `Pair` value. |
| `Order` | A number: the smallest runs first. |

A column headed with a section and a key, such as `[General] ip0`, sets this one value in the INI of
its row, so one INI can serve several appliances. The template explains all thirteen columns on its
`README` sheet, and so does [the guide, section 4](GETTING-STARTED.md#4-the-workbook).

No password goes into the workbook.

## Common tasks

Run each of these from the folder of the script. `UAG1`, `UAG3` and `UAG9` are examples of a `Name`
in the workbook. A row to deploy also needs its `IniFile` and, for a new VM name, its `NewName`.

The tasks which deploy share the same values, so they are set once per PowerShell window:

```powershell
$fleet = @{
    Workbook          = './uags.xlsx'
    IniFolder         = './ini'
    UagDeployScript   = '~/uagdeploy-2609/uagdeploy.ps1'
    OvaPath           = '~/uagdeploy-2609/euc-unified-access-gateway-26.09.0.0-12345678_OVF10.ova'
    PackageRelease    = '26.09'
    VCenter           = 'vc.example.test'
    VCenterCredential = Get-Credential -Message 'vCenter account for the UAG deployments'
}
```

`./ini` holds one deployment INI per new appliance. An export writes a deployable one, and [the
guide, section 4.2](GETTING-STARTED.md#42-from-an-export-to-a-deployment-ini), shows how to turn it
into the INI of a replacement. Three things to know:

- **The first one.** No appliance has started from such an INI on a live system yet. Begin with a
  new appliance nobody depends on, or use an INI kept from an earlier deployment.
- **The certificates.** An export never holds the private keys of the two interface certificates.
  Name their PFX files in the INI (`pfxCerts` in `[SSLCert]` and in `[SSLCertAdmin]`), or the new
  appliance comes up with self-signed ones.
- **The place in vCenter.** The target, the datastore, the networks and the VM folder an INI leaves
  empty are copied from a running VM: the one in `VmName`, else in `Name`.

**Back up the fleet**

```powershell
./UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx
```

**Check the fleet.** Leave `-IniFolder` out while no row names an INI: the settings are then not
compared, and the check says `[not run]`. The VM check needs `-VCenterCredential` and an INI whose
`target` names the vCenter.

```powershell
./UAG-Automated-Deploy.ps1 -Mode Verify -Workbook ./uags.xlsx -IniFolder ./ini -InService
```

**Deploy a new appliance.** The first line is the dry run. The second creates the VM.

```powershell
./UAG-Automated-Deploy.ps1 -Mode Deploy @fleet -Only UAG9
./UAG-Automated-Deploy.ps1 -Mode Deploy @fleet -Only UAG9 -SkipCertificateCheck -Apply
```

`-SkipCertificateCheck` is there because a new appliance starts with a self-signed certificate,
unless its INI names a trusted one.

**Upgrade an appliance in place.** The settings of the old appliance are saved, its VM is shut down,
and the new one takes its addresses. The load balancer and DNS do not change. The appliance is out
of service meanwhile, 15 to 20 minutes on the authors' test systems.

```powershell
./UAG-Automated-Deploy.ps1 -Mode Cycle @fleet -Only UAG3 -InPlace -ImportAfterDeploy -RetireOld
./UAG-Automated-Deploy.ps1 -Mode Cycle @fleet -Only UAG3 -InPlace -ImportAfterDeploy -RetireOld `
    -SkipCertificateCheck -Apply
```

The old VM stays powered off. **To go back:** power the new VM off, then the old one on.
`-RetireOld` prints a checklist for later; it deletes nothing.

Without `-InPlace` the new appliance gets addresses of its own and both run side by side until the
traffic moves. This way is **not yet proven on a live system**. [The guide, section
9](GETTING-STARTED.md#9-upgrade-process-options-and-the-cut-over), compares the two.

**Put a saved configuration back.** The first line is the dry run. `-FromRun` names the run folder
of an export. An import restarts the edge services of the appliance: run it in a maintenance window.

```powershell
./UAG-Automated-Deploy.ps1 -Mode Import -Workbook ./uags.xlsx -Only UAG1 `
    -FromRun ~/UAG-Automation/runs/20261222-143005-export
./UAG-Automated-Deploy.ps1 -Mode Import -Workbook ./uags.xlsx -Only UAG1 `
    -FromRun ~/UAG-Automation/runs/20261222-143005-export -Apply
```

**Continue a run which stopped.** `summary.txt` in its run folder has this command ready to copy.

```powershell
./UAG-Automated-Deploy.ps1 -Resume ~/UAG-Automation/runs/20261222-150112-cycle -Apply
```

**Run it by answering questions.** With no parameter, the script asks for what a run needs, one
question at a time, shows the dry run, and prints the same run as one command line.

```powershell
./UAG-Automated-Deploy.ps1
```

## How it protects the fleet

- **Dry run first.** `Import`, `Deploy` and `Cycle` change nothing until `-Apply` is added. They
  then ask for a phrase such as `DEPLOY 1` before they start.
- **Checked before anything is created.** The dry run reads the INI, the addresses, the VM names and
  the VM folder, and stops at the mistakes it knows. A datastore or a network typed into an INI is
  not looked up.
- **A way back at every step.** An import takes a full backup first. An in-place upgrade keeps the
  old VM powered off, and powers it on again when the deployment of its replacement fails. When the
  new appliance runs but fails its checks, both VMs stay as they are, and the console names the
  steps by hand.
- **No VM is replaced unasked.** A VM with the name of the new one, in the vCenter folder the new
  one goes to, is replaced only with `-AllowOverwrite`, with `-NoVCenterCheck` (which looks no name
  up), or by the `-Resume` of a cycle whose failed attempt left it. A VM of the name in another
  folder is reported and kept, but this is **not yet proven on a live system**. So give each new VM
  a name no other VM in vCenter carries.
- **Verified through the appliance itself.** An appliance counts as deployed when its checks pass,
  never because OVF Tool said so. The evidence stays in the run folder.
- **Passwords stay out of sight.** They are never in the workbook, and are masked in every console
  line and log of the script. A SecretManagement vault can hold them.

Two limits to know: Omnissa's own package hands the root, admin and vCenter passwords to OVF Tool on
a command line of the local computer, and the certificate of vCenter is verified only with
`-VerifyVCenterCertificate`. [SECURITY.md](SECURITY.md) has the rest, and how to harden a
deployment.

## When something stops

A dry run keeps no files: its console says what to fix. For every other run:

1. Open `summary.txt` in the run folder. It says what ran, what failed and what to do next, with the
   command to resume.
2. `errors.log` has every failure and warning, `console.log` has everything the console showed.
3. [The guide, section 13](GETTING-STARTED.md#13-troubleshooting), lists the messages, what each one
   means and its cure.

Exit codes: `0` every appliance finished, `1` at least one did not, `2` nothing was selected or the
run was canceled.

## Documentation

The guide comes in three forms with the same content:

- [Markdown](GETTING-STARTED.md), for reading on GitHub
- [PDF](Getting-Started.pdf)
- [Word](https://github.com/SquidlyMan/UAG-Automated-Upgrade/blob/main/Getting-Started.docx), on the
  GitHub page only: **not part of the ZIP download**

| Topic | Section of the guide |
|---|---|
| A first run, from an empty machine to a first deployment | [1.1](GETTING-STARTED.md#11-the-short-path-a-first-run-step-by-step) |
| The words it uses: quiesce, cut-over, prepared INI, block | [1.2](GETTING-STARTED.md#12-words-used-in-this-guide) |
| The checklist of software, files, passwords and certificates | [2](GETTING-STARTED.md#2-the-checklist-before-the-first-run) |
| Setup, OVF Tool, the guided run, the settings file | [3](GETTING-STARTED.md#3-setting-up) |
| The workbook and the INI files | [4](GETTING-STARTED.md#4-the-workbook) |
| Every mode step by step: what it prints, writes and stops at | [5](GETTING-STARTED.md#5-the-flow-step-by-step) |
| Use cases: VM names, VM folders, limited vCenter rights | [6](GETTING-STARTED.md#6-use-cases-which-setup-calls-for-which-run) |
| Sign-in, passwords, vaults, admin SAML | [7](GETTING-STARTED.md#7-authentication-credentials-and-secrets) |
| The seven checks | [8](GETTING-STARTED.md#8-verification-what-deployed-means) |
| Side by side or in place, blocks, the cut-over | [9](GETTING-STARTED.md#9-upgrade-process-options-and-the-cut-over) |
| The rules of an import | [10](GETTING-STARTED.md#10-import-the-safety-rules) |
| What the dry run refuses, and how the placement is found | [11](GETTING-STARTED.md#11-deploy-what-the-dry-run-refuses) |
| Known behaviors of the appliance and of Omnissa's package | [12](GETTING-STARTED.md#12-known-behaviors-of-the-appliance-and-the-deployment-package) |
| Troubleshooting | [13](GETTING-STARTED.md#13-troubleshooting) |
| Every parameter | [14](GETTING-STARTED.md#14-parameter-reference) |
| Security in plain words | [15](GETTING-STARTED.md#15-security-in-plain-words) |

## What has run live, and what has not

On the authors' test systems, from Windows and macOS: `Export`, `Verify`, `Import` into the same
appliance, `Deploy`, and the cycle in place, one appliance at a time and, from Windows, two at a
time.

Not yet on a live system: the cycle side by side, `-RenameOld`, a deployment straight from an
export, override columns, credentials from a vault, the run by questions from start to end, vCenter
6.5 to 6.7, Linux as the computer which deploys, and the changes of 0.11.22.
[NOT-YET-PROVEN.md](NOT-YET-PROVEN.md) is the whole list, with what would prove each
point. Each of these belongs on a test appliance first.

## What is in the download

| File | What it is |
|---|---|
| `UAG-Automated-Deploy.ps1` | The script. |
| `README.md` | This page. |
| `GETTING-STARTED.md`, `Getting-Started.pdf` | The full guide, as Markdown and as PDF. |
| `uags-template.xlsx`, `uags-template.csv` | The workbook template, for Excel and as plain text. |
| `SECURITY.md` | What the script does with passwords, its known limits, how to report a finding. |
| `NOT-YET-PROVEN.md` | What no live run has proven yet. |
| `CHANGELOG.md` | The changes of each release. |
| `LICENSE` | The MIT License, with the unsupported-tool and trademark statement. |
| `SHA256SUMS.txt` | The hash of every file, to check the download. |

Omnissa's deployment package, the OVA and OVF Tool are not in it: they come from their vendors.

The repository on GitHub also shows the Word form of the guide (`Getting-Started.docx`), the source,
the tests and the build tools. No run needs them, and **Download ZIP** leaves them out.

## For contributors

A `git clone` brings everything. The script is assembled from the files under `src/parts/`, every
test runs offline, and
[CONTRIBUTING.md](https://github.com/SquidlyMan/UAG-Automated-Upgrade/blob/main/CONTRIBUTING.md) has
the layout, the rules and the commands.

Two tools by the same author stand in
[companions/](https://github.com/SquidlyMan/UAG-Automated-Upgrade/tree/main/companions), each on its
own and under the same license:

- `Get-UAGServerCertificate.ps1` inspects, backs up, exports and rotates the certificates of an
  appliance.
- `Repair-UagIdpMetadata.ps1` repairs identity-provider metadata which UAG 26.06 to 26.09.0 do not
  accept for the admin sign-in (UAG-14582, resolved in 26.09.1).

## Help and credits

Questions and problems go to the
[issues](https://github.com/SquidlyMan/UAG-Automated-Upgrade/issues) of the repository, answered on
a best-effort basis. Leave out host names, addresses and account names. A security finding never
goes there: [SECURITY.md](SECURITY.md) says how to report it privately.

Author: Dean Flaming. Contributors: Nguyen Kim (the original scripts the suite grew from), Chad
Ingram (testing, and placement discovery, `-RenameOld` and the vCenter 6.x support, taken from
Chad's UAG-Replace) and Graeme Gordon (the ideas behind the settings file, `-Pick` and the passwords
of the extra Admin UI users, from Graeme's BulkDeployUAG; ideas only, no code was copied).

Thanks to everyone who tested the tool and sent feedback.

Omnissa's own documentation: [Unified Access Gateway](https://docs.omnissa.com/) and its
[REST API](https://github.com/euc-dev/uag-apis).

MIT License, copyright (c) 2026 Dean Flaming and contributors. Omnissa, Unified Access Gateway,
Workspace ONE, Omnissa Access and Horizon are trademarks of Omnissa, LLC; VMware, vSphere, vCenter
and OVF Tool are trademarks of Broadcom Inc. or its subsidiaries. They are named here only as the
products the tool works with.

Built with Claude Code.
