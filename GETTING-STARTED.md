# Getting Started with the UAG Automated Deployment Tool

This guide takes an administrator from an unopened package to a verified upgrade cycle of a fleet of
Omnissa Unified Access Gateway (UAG) appliances with `UAG-Automated-Deploy.ps1`. It says where to
start, what to gather and from whom, how to set the tool up, what each step prints and produces, and
what to do when something stops. The short `README.md` next to the script is the front door; this
guide is the full detail. `./UAG-Automated-Deploy.ps1 -Help` prints the same facts as terminal pages;
the parameter reference at the end of this guide is taken from it at build time.

**Unsupported community tool.** The script is not an Omnissa product and is not covered by any Omnissa
support agreement. It is provided "as is"; the administrator validates it in a lab, on a sacrificial
appliance, before any production use. See `LICENSE` (the MIT License).

## 1. Where to start

The tool is one PowerShell script driven by one workbook of appliances. Five modes cover the upgrade
cycle:

| Mode | In one sentence | Changes anything? |
|---|---|---|
| `Export` | Saves everything an appliance will give back: the settings, a deployable INI with its side files, the public certificates, the SAML metadata. | No |
| `Verify` | Proves an appliance is deployed as intended: the VM, the stats, the release, the services, quiesce, the health URL, the configuration key by key. | No |
| `Import` | Puts a saved configuration back into an appliance, one at a time, with a backup first and a read-back after. | Yes, with `-Apply` |
| `Deploy` | Runs Omnissa's `uagdeploy.ps1` once per INI after a dry run which refuses the layouts known to fail, then verifies the new appliance. | Creates VMs, with `-Apply` |
| `Cycle` | Replaces each appliance: export, deploy and verify the replacement, import, verify again, move the traffic by quiesce; or, with `-InPlace`, shut the old appliance down and put the replacement on its addresses (no load balancer change). The rows sharing a `Pair` value form a block replaced together; blocks run one after the other. | Creates VMs, changes appliances, moves traffic or shuts appliances down, with `-Apply` |

**The shortest start is section 1.1.** It lists what is needed, then walks from an empty machine
to a first deployment, one step at a time: what to do, the command, and what the console shows when
the step went right.

**The script can also ask for everything.** Run `./UAG-Automated-Deploy.ps1` in a console and
the script asks for what the run needs, one question at a time: what to do, which workbook, where
the files are. It then prints the same run as one command line, shows the plan, and asks before it
changes anything (section 3.6). Every question has a parameter of its own, so a run answered once at
the keyboard can be repeated unattended from the printed line.

The guided run needs a workbook. Fill it first (section 4); without one the first questions cannot be
answered.

Read in this order:

1. Section 1.1, the short path: what is needed and a first run, step by step.
2. Section 1.2, the words this guide uses.
3. Section 2, the checklist. Most of the waiting in a first upgrade is waiting for someone else's
   file or password; the checklist names each item, what it is and who usually has it.
4. Section 3, the setup, then section 4, the workbook. Fill the workbook before the guided run of
   section 3.6.
5. Section 5, the flow: what each step prints, what it writes and where it stops. Run the steps on a
   sacrificial appliance first, in the order given.
6. Section 6, the use cases: which run fits which setup. Side by side or in place, new VM names or
   the old ones, the VM folder of the new VMs, a vCenter account with limited rights.
7. Sections 7 to 11 when a detail matters: authentication and secrets with the vCenter certificate
   and the vCenter rights (7.1 to 7.3) and the sign-in browser (7.5), verification, the
   cycle with its two upgrade options (side by side, or in place), its blocks (what runs at the
   same time, what does not, and how to read a block run), the rename of the old VM (9.8) and the
   question before a hard power-off (9.9), the import rules, the deploy refusals with the placement
   discovery (11.1) and Workspace ONE Intelligence (11.2).
8. Section 15, security, before the first production run. `SECURITY.md` in the package is the same
   in short.
9. Section 13, troubleshooting, when a run stops, and section 14, the parameter reference, when a
   switch needs looking up.

An administrator with command lines written for an earlier version reads section 17 first: it lists
what changed since 0.9.0 and what each change asks for.

After any run but a dry run, the first file to open is `summary.txt` in the run folder (Step 6): it says what ran,
where each appliance stands, what failed and what to do next.

`Export` and `Verify` only read from the appliances; they write files to the run folder and need no
`-Apply`. `Import`, `Deploy` and `Cycle` are dry runs until `-Apply` is added, and then ask for a
confirmation phrase (`IMPORT <n>`, `DEPLOY <n>`, `CYCLE <n>`, with the number of appliances) unless
`-Force`.

### 1.1 The short path: a first run, step by step

This section is the whole start, in order: first what to have ready, then each step from an empty
machine to a first deployment. Each step says what to do, gives the command when there is one, says
what the console shows when the step went right, and names the section with the full detail. Nothing
here is new: it is the rest of this guide, put in order and kept short.

The guided run (section 3.6) asks for the same values one question at a time. The authors have not
yet run it from its first question to its end on a live system, so the short path gives the
commands.

**What is needed**

On the machine which runs the script:

- **PowerShell 7.3 or later** (`pwsh`), on Windows, macOS or Linux. The live deployments so far ran
  from Windows and macOS; from Linux none has yet (`NOT-YET-PROVEN.md`). Windows PowerShell
  5.1, the one built into Windows, does not run the script. PowerShell 7 comes from
  <https://github.com/PowerShell/PowerShell/releases>; on macOS also from
  `brew install --cask powershell`.
- **The ImportExcel module**, for a workbook saved as `.xlsx` (a `.csv` workbook needs none). It
  comes from the PowerShell Gallery (step 4 below).
- For a deployment: **Omnissa's deployment package** (`uagdeploy.ps1` with `uagdeploy.psm1`) and
  **the UAG OVA**, both of the target release. They are two downloads of the same release on the
  Omnissa download page of Unified Access Gateway: the "PowerShell scripts" zip and the VMware
  vSphere OVA. And Broadcom's **OVF Tool**, from Broadcom's developer downloads (the vSphere team
  usually has the installer), installed where `uagdeploy.ps1` looks for it (step 6 below).
- For an appliance whose Admin UI sign-in goes through an identity provider (admin SAML on):
  **Chrome or Edge**.

Files:

- **The workbook**: a copy of `uags-template.xlsx` (or `.csv`) with one row per appliance.
- For a deployment: **one deployment INI per new appliance**, made from an export or kept from the
  last deployment, and **the files it points at**, such as the PFX files of the two interface
  certificates and the metadata of the identity provider. A row can also deploy from a saved
  export, with no INI file at all (section 4.5).

Accounts and passwords. None of them goes into the workbook or an INI: the script asks for each
once per run.

- **The UAG local admin** of the appliances running today, or, for an appliance with admin SAML on,
  a person who can sign in at the identity provider.
- For a deployment: **a root and an admin password** for the new appliances, chosen to the policy
  of section 2.3; **the UEM console password** when an INI has UEM sections; **a vCenter account**
  which may read the inventory and deploy an OVF (section 7.3), and **the host name of the vCenter
  Server** (`vc.example.test` in this guide).

Network and names, from the machine which runs the script:

- **TCP 9443** to the management interface of every appliance: the name in its `Fqdn` cell.
- **TCP 443** to the Internet interface of every appliance (the health URL) and to vCenter, and
  whatever OVF Tool needs to reach the ESXi hosts.
- **DNS**: every `Fqdn` resolves, and is in the allowed host header list of its appliance. For a
  new appliance with admin SAML on, its `Fqdn` is the name the identity provider knows it by.

Section 2 is the full checklist, with who usually has each item.

**Set up the machine, once**

**1. Open PowerShell 7.** On Windows: Windows Terminal with PowerShell (not Windows PowerShell), or
`pwsh` in any console. On macOS and Linux: Terminal, then `pwsh`. Every command of this guide is
typed at this prompt.

```powershell
$PSVersionTable.PSVersion
```

When it went right: the prompt starts with `PS`, and the version is 7.3 or later. Section 3.2.

**2. Get the package, check it, unzip it, go to its folder.** The package comes from the tool's
GitHub repository in one of two ways, with the same files. The zip of a release,
`UAG-Automated-Deploy-<version>.zip`, has its SHA-256 in `<zip>.sha256` on the release page. The
button **Code**, then **Download ZIP** on the front page gives the same files in a folder of
another name. A zip passed on by a
colleague is checked against the value the sender gives through a second channel. The commands run
in the folder holding the zip (for example after `Set-Location ~/Downloads`). The zip of a release
holds one folder, `UAG-Automated-Deploy-<version>`: it is unzipped into the home folder, then
renamed. The folder holding `UAG-Automated-Deploy.ps1` is the tool folder of this guide, here
`~/UAG-Automation-Tool/`.

```powershell
$sum = (Get-FileHash -Algorithm SHA256 ./UAG-Automated-Deploy-<version>.zip).Hash
$sum -eq '<the value of the sender>'
Expand-Archive ./UAG-Automated-Deploy-<version>.zip -DestinationPath $HOME
Rename-Item "$HOME/UAG-Automated-Deploy-<version>" UAG-Automation-Tool
Set-Location ~/UAG-Automation-Tool
```

When it went right: the second line prints `True` (the comparison ignores capital and small
letters: `Get-FileHash` prints capitals, while `<zip>.sha256` holds small letters), and the prompt
then stands in the tool folder. **Download ZIP** gives `UAG-Automated-Upgrade-main.zip`, with one
folder of this name; it is unzipped and renamed the same way. GitHub gives no hash for this zip:
step 5 finds a damaged file in it, and section 15.6 says how to prove where it comes from. On
Windows the files of this folder are then unblocked once:
`Get-ChildItem -Recurse | Unblock-File`. Sections 3.1 and 15.6.

**3. Show the help.** It prints the disclaimer and the help pages, and changes nothing.

```powershell
./UAG-Automated-Deploy.ps1 -Help
```

When it went right: the disclaimer stands first, then the pages. When PowerShell refuses to run the
script, the usual remedy is `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`. Section 3.2.

**4. Install the ImportExcel module.**

```powershell
Install-Module ImportExcel -Scope CurrentUser
```

When it went right: the prompt comes back with no error in red. PowerShell may first ask whether
to install from the PowerShell Gallery; `Y` answers yes. Section 3.3.

**5. Check the files.** `SHA256SUMS.txt` lists the hash of every file of the package. In the tool
folder:

```powershell
Get-Content ./SHA256SUMS.txt | ForEach-Object {
    $hash, $file = $_ -split '  ', 2
    $found = (Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash
    if ($found -ne $hash) { "differs: $file" }
}
```

When it went right: the command prints nothing. A line `differs: <file>` names a damaged file, and
after an error in red a missing one: get the package again. The list comes with the files, so it
finds a damaged or incomplete copy, not one changed on purpose; the hash of step 2 does. Sections
3.4 and 15.6.

**6. Put Omnissa's package, the OVA and OVF Tool in place** (for a deployment only). `uagdeploy.ps1`,
`uagdeploy.psm1` and the OVA go together into one folder, for example `~/uagdeploy-2609/`. On
Windows this folder is unblocked once too, since a blocked `uagdeploy.ps1` fails inside the child:
`Get-ChildItem -Recurse ~/uagdeploy-2609 | Unblock-File`. OVF Tool goes where `uagdeploy.ps1` looks
for it. On Windows: the default folder of its installer. On Linux: `/usr/bin/ovftool`, or a link
there to the installed program. On macOS, which protects `/usr/bin` so no link can be made there:
the line `$unixOvftoolPath="/usr/bin/ovftool"` of `uagdeploy.ps1` is changed to the place of the
installed `ovftool` (for example `$unixOvftoolPath="/usr/local/bin/ovftool"`).

When it went right: the dry run of step 11 below prints no line `uagdeploy.ps1 looks for OVF Tool
at ...`. Section 3.5.

**Look at the fleet, reading only**

**7. Fill the workbook.** `uags-template.xlsx` is copied to `uags.xlsx`, and its example rows are
replaced with the fleet; the header row stays as it is. Per appliance: `Fqdn`, the name of its
management interface; `Name`, a label, best the VM name of the appliance in vCenter (`Deploy` and
`Cycle` look the VM up by `Name` when `VmName` is blank; section 4.1); `Enabled`, `Y`. An appliance
with admin SAML on gets `SAML` in `AuthMode`.

When it went right: the next run lists the rows under `Rows`, each with its row of the sheet. An
`Enabled` cell the script does not know stops the run before any work, and names the row.
Section 4.

**8. Export: the first run.** It saves what each appliance can give back: its settings, a
deployable INI and its public certificates. The export is the record of the fleet and its rollback.
It changes nothing.

```powershell
./UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx -ThrottleLimit 1
```

The script asks for the UAG local admin once, unless every row uses `AuthMode SAML`; such a row
opens a browser for its sign-in instead. When it went right: the `Results` table shows `ok` for
each row, and the last lines name the run folder with its `summary.txt`. An admin interface with a
self-signed certificate fails with a certificate error; on a trusted management network
`-SkipCertificateCheck` lets the run through. Step 1 of section 5.

**9. Verify, reading only.** The seven checks of section 8 on every appliance. The rows name no
INI yet, so the checks have no INI to compare against: the release and the quiesce mode are
reported, not judged; the services expected to run are the ones the appliance itself has turned
on; and check 1 (the VM in vCenter) is not run, since no INI names a vCenter. The sign-in is the
one of step 8, and `-SkipCertificateCheck` is added when step 8 needed it.

```powershell
./UAG-Automated-Deploy.ps1 -Mode Verify -Workbook ./uags.xlsx
```

When it went right: no check of an appliance reads `[FAILED]` (each reads `[ok]`, or `[reported]`
or `[not run]` where there is nothing to compare against, which is no failure), and the `Results`
table shows the step `verify` with `ok` for each row. Once the rows name their INIs, an appliance
in service whose INI says `quiesceMode=true` fails check 5; `-InService` is the switch for a fleet
in service. Step 2 of section 5.

**A first deployment: one new appliance**

The safest first deployment is one new appliance which replaces nothing: a row of its own, with a VM
name nobody uses (`NewName`) and addresses nobody uses. Its INI is made from the export of step 8
above, as section 4.2 shows, with the addresses of the new appliance. No appliance has started from
such an INI on a live system yet (`NOT-YET-PROVEN.md`), so nothing may depend on this first
one; an INI kept from an earlier deployment is the proven way. Where the INI holds a name of
the exported appliance, the new one gets its own: `uagName`, and `allowedHostHeaderValues` when it
lists names (the `Fqdn` of the new row goes there). Section 4.4 lists the keys which usually hold
such names. The INI goes into a folder of its own, made once in the tool folder:

```powershell
New-Item -ItemType Directory ./ini
```

`UAG9.ini` is saved in this folder, and the row is added to the workbook. For example:

| Fqdn | Name | IniFile | Enabled | NewName | VmName |
|---|---|---|---|---|---|
| `uag9-adm.example.test` | `UAG9` | `UAG9.ini` | `Y` | `UAG9-2609` | `UAG1` |

`VmName` names a VM whose vCenter placement (cluster, datastore, port groups, VM folder) the new VM
copies where its INI says nothing (section 11.1). This VM is only read.

**When the exported appliance has admin SAML on, the new one has it too:** the INI of an export
carries the section `[adminSAMLSettings]` as the appliance holds it. The script then verifies the
new appliance through a browser sign-in at the `Fqdn` of its row (Step 3 of section 5). Before step
12: the name `uag9-adm.example.test` resolves to the management address of `UAG9.ini`, the
identity-provider administrator has added the new appliance under this name (as for every
appliance with admin SAML), and somebody stays at the console for the sign-in. The simplest first
test uses the export of an appliance whose admin SAML is off.

**10. Keep the vCenter credential for this PowerShell window.**

```powershell
$vc = Get-Credential -Message 'vCenter account for the UAG deployments'
```

The user name is written in full, for example `svc-uagdeploy@vsphere.local`. When it went right: the
prompt comes back, and `$vc` holds the credential until the window closes. Step 3 of section 5.

**11. The dry run.** It checks everything and changes nothing. An INI made from an export names
no OVA and no vCenter (its `source` and `target` are empty), so `-OvaPath` names the OVA of step 6
and `-VCenter` the vCenter Server.

```powershell
./UAG-Automated-Deploy.ps1 -Mode Deploy -Workbook ./uags.xlsx -Only UAG9 `
    -IniFolder ./ini -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `
    -OvaPath ~/uagdeploy-2609/euc-unified-access-gateway-26.09.0.0-12345678_OVF10.ova `
    -VCenter vc.example.test -PackageRelease 26.09 -VCenterCredential $vc
```

On a console the dry run asks two questions. First the placement read from the VM of `VmName` is
shown, with `Deploy the new UAG9-2609 to the same placement? (Y/n)`: Enter takes it. Then, once per
datacenter, `vCenter folder above the datacenter 'DC1', as the vSphere Client shows it ...`. This
is not the VM folder (the placement holds the VM folder already) but a folder the datacenter itself
sits in: Enter, the top level, is the answer unless the vSphere Client shows the datacenter inside
a folder. `-DatacenterFolder` answers it in advance (section 11.1). Two more questions can come:
the repair question of section 10.1, when the INI turns admin SAML on and the identity provider
signs with a certificate marked CA:TRUE, and the question for a Workspace ONE Intelligence
credentials file (section 11.2). When it went right: `Validation passed for 1 INI file(s):`, `yes`
under `Name free` in the `vCenter` table, `no answer (ICMP, TCP 443, TCP 9443)` for each address,
and last `DRY RUN: nothing was created.` A refusal names the line to fix (section 11). Step 3 of
section 5.

**12. The deployment.** The same command with `-SkipCertificateCheck -Apply`, since a new
appliance presents a self-signed certificate.

```powershell
./UAG-Automated-Deploy.ps1 -Mode Deploy -Workbook ./uags.xlsx -Only UAG9 `
    -IniFolder ./ini -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `
    -OvaPath ~/uagdeploy-2609/euc-unified-access-gateway-26.09.0.0-12345678_OVF10.ova `
    -VCenter vc.example.test -PackageRelease 26.09 -VCenterCredential $vc `
    -SkipCertificateCheck -Apply
```

The apply is a run of its own: nothing of the dry run is kept, so the questions of step 11 come
again and are answered the same way. An INI with `quiesceMode=true` then brings one question before the
plan: whether to put the new appliance into service once it is verified (`-IntoService` or
`-StayQuiesced` on the command line answers it in advance). Then the script asks for the phrase
`DEPLOY 1`, for the root and the admin password of the new appliance, each twice, and for the UEM
console password when the INI has UEM sections. A wrong UEM password is a failed login on the
tenant's service account and can lock it: confirm it in the UEM console first (section 2.3).

The upload takes about ten minutes on the authors' test systems; stay at the console. When the INI
turns admin SAML on, the console rings once the new appliance answers after its first boot, and a
browser opens on the admin page of `uag9-adm.example.test` for the sign-in at the identity
provider, to be finished within 5 minutes (after them the script asks whether to open it again;
section 7.5).

When it went right: `[OvfDeployed] UAG9-2609` after the upload, the wait for the new appliance, the
seven checks and `[verified] UAG9-2609`. After a yes at the into-service question the way into
service follows, and ends with `[in service] UAG9-2609`. Under `Done.` and its figures, the line
`Rows: 1 of 1 ...` says where the appliance stands. Step 3 of section 5.

**13. Read `summary.txt`.** It stands in the run folder named at the end of the run, for example
`~/UAG-Automation/runs/20261123-143005-deploy/`. When it went right: its `Why:` line reads `the run
ended: every row it worked on reached its end; exit code 0.` Otherwise its part `What failed, and
what to do next` says what to do, with the command to resume. Step 6 of section 5.

**14. Choose the run for the fleet.** Section 6 says which run fits which setup: side by side or in
place, new VM names or the old ones, the VM folder of the new VMs, a vCenter account with limited
rights. Every run is a dry run first, and the first run which changes appliances runs on a
sacrificial appliance (section 2.5). Before those runs the row `UAG9` gets `N` in `Enabled`, or is
deleted from the workbook, so they leave the test appliance out: left in, a cycle takes it for one
more appliance to replace, and an in-place cycle stops in its dry run (`rows UAG1 and UAG9 name the
same VM to shut down ('UAG1')`). The test appliance of step 12 above stays until somebody deletes
its VM in the vSphere Client: the script itself never deletes a VM.

### 1.2 Words used in this guide

| Word | Meaning |
|---|---|
| Appliance | One Unified Access Gateway virtual machine. |
| Row | One line of the workbook. One row describes one appliance (section 4). |
| Old appliance, replacement | In `Deploy` and `Cycle`: the appliance running today, and the new one built to take its place. |
| Side by side, in place | The two ways to replace an appliance (section 9). Side by side, the replacement gets new addresses and both run during the change. In place, the old appliance is shut down and the replacement takes its addresses. |
| Dry run | A run which checks everything and prints its plan, but creates, changes and sends nothing. `Import`, `Deploy` and `Cycle` stay dry runs until `-Apply` is added. |
| Confirmation phrase | The words the script asks the administrator to type before real work, for example `DEPLOY 2` for two appliances. `-Force` skips it. |
| Run folder | The folder each run creates under `~/UAG-Automation/runs/`, named after its start time and mode, for example `20261118-143005-export`. Everything the run writes lands there. |
| Manifest | `manifest.json` in the run folder: what was run and with which parameters, never a password. `-Resume` reads it. |
| State file | `state/<Name>.json` in the run folder, one per row: how far the row got. |
| Summary, console log, error log | Three files every run folder holds since 0.10.3. `summary.txt` is the run on one page: what ran, where each row stands, what failed, what to do next. `console.log` is what the console showed. `errors.log` is every failure and warning. Step 6 says which file answers which question. |
| Step | One stage of a row's work, for example export, shutdown, deploy, verify, import, cut-over. The results table names the step where each row ended. |
| Action needed, for review | Two row results which stop a cycle after its block: the script cannot tell the state is safe, or an import read back with differences. Step 6 lists every result. |
| Edge service | A gateway function configured on the appliance: Horizon, Web Reverse Proxy, Tunnel, Content Gateway, Secure Email Gateway. |
| Deployment INI | The text file describing one new appliance for Omnissa's PowerShell deployment: a `[General]` section with the VM name, the addresses and the vSphere placement, then one section per edge service. |
| OVF keys | The keys of `[General]` saying where and how vSphere creates the VM: `name`, `source`, `target`, `ds`, `deploymentOption`, `netInternet`, `netManagementNetwork`, `netBackendNetwork`. |
| Placement | Where a VM lives in vCenter: its datacenter, its cluster or ESXi host, its VM folder, its datastore and its port groups. The script reads the placement of the VM being replaced to fill what an INI leaves out (section 11.1). |
| VM folder | A folder of the "VMs and Templates" view of the vSphere Client, under a datacenter, holding VMs. The INI key `folder` names one as a path, for example `UAG/Prod`. A deployment whose INI names none creates its VM at the top level of the datacenter; the script fills the key from the VM being replaced where it can (sections 6 and 11.1). |
| Side files | Files an INI points at instead of holding their content: certificates (PEM), SAML metadata (XML), SSH keys (`.pub`), PFX files. |
| uagdeploy, the module | Omnissa's deployment package: `uagdeploy.ps1`, the script an administrator runs by hand for one appliance, and `uagdeploy.psm1`, its module ("the module" in this guide). This tool runs it unchanged. |
| OVF Tool | Broadcom's command-line program (`ovftool`) which uploads the OVA into vCenter and creates the VM. `uagdeploy.ps1` calls it. |
| Child | One run of `uagdeploy.ps1`, started by this script for one replacement. It runs in this console or, on Windows with `-ThrottleLimit` above 1, in a window of its own. |
| Prepared INI | A copy of the administrator's INI with the missing vSphere keys filled in by the script, with the VM name of the `NewName` cell when the cell names another one, and with the values of the override columns (sections 4.1, 4.4 and 11.1). The administrator's own file is never changed. |
| Override column | A workbook column headed `[Section] key`, such as `[General] ip0`. A filled cell sets this key for its row; a blank cell changes nothing (section 4.4). |
| Baseline | The export of an appliance the administrator saved as right, kept in a folder next to the workbook. A row with a blank `IniFile` deploys from it (section 4.5). |
| Template | An INI named by several rows. Each row deploys it with its own VM name and its own values (section 4.4). |
| Launch copy | A short-lived copy of the INI with the vCenter password in it, made for one child and deleted the moment the child ends (section 15.1). |
| Settings aggregate | The whole configuration of an appliance as one JSON document, the same content as the Admin UI's JSON export. `Import` puts it back. |
| Quiesce | The appliance setting Quiesce Mode (Admin UI, System Configuration). A quiesced appliance keeps running but answers its health URL with 503, so the load balancer sends it no new sessions. Un-quiesced, it answers 200 and takes traffic. |
| Health URL | The address the load balancer probes: `https://<Internet address>/favicon.ico`, unless the appliance sets its own `healthCheckUrl`. |
| Cut-over | The moment traffic moves from the old appliance to its replacement. Side by side, the script un-quiesces the new one, then quiesces the old one (section 9.4). |
| Drain | With `-DrainSeconds`, in place: the old appliance is quiesced and left running this long before its shutdown, so open sessions can end (section 9.2). |
| Soak period | The time the old appliance is kept, quiesced or powered off, after the cut-over, until the organization trusts the replacement. The organization chooses its length. |
| Block, Pair | A block is a group of rows the cycle replaces together. Rows sharing one value in the `Pair` column form one block, and blocks run one after the other (section 9.6). In an in-place run, two appliances behind one load balancer never share a `Pair` value. |
| JWT, Basic | Two ways the script signs in with the local admin. `JWT`, the default, sends the password once and then uses a short-lived token. `Basic` sends the password with every request. |
| Admin SAML, IdP | Admin SAML means the Admin UI sign-in goes through an identity provider (IdP), such as Omnissa Access, instead of the local admin password. With admin SAML on, the local admin cannot sign in, so such rows use `AuthMode SAML` and a browser window. |
| Sign-in browser, profile | The browser in which the administrator signs in for a row with `AuthMode SAML`. A profile is the folder in which a browser keeps its cookies and settings; the script gives this browser a profile of its own, never the administrator's. By default every sign-in gets a new browser on a new profile; with `-SharedBrowserProfile` one browser window takes every sign-in of a run (section 7.5). |
| IdP metadata | An XML file from the identity provider describing it, with its signing certificate. The appliance needs it to trust the IdP. |
| CA:TRUE, CA:FALSE | A mark inside a certificate. CA:TRUE says the certificate may sign other certificates, as a certificate authority does; CA:FALSE says it may not (a "leaf" certificate). Unified Access Gateway 26.06 to 26.09.0 ignore an IdP signing certificate marked CA:TRUE for the admin SAML sign-in (section 2.4). |
| Re-wrapped copy | A copy of the IdP metadata in which a signing certificate marked CA:TRUE is replaced by a new one marked CA:FALSE, holding the very same public key. The appliance accepts it, and what the identity provider signs still verifies. The script makes such a copy on request and keeps it in the run folder (section 10.1). |

## 2. The checklist before the first run

The columns say what the item is, which modes need it, and where it usually comes from. The "who"
column is a suggestion for a typical organization; the names differ everywhere.

### 2.1 Software on the machine running the script

| Item | What it is | Needed for | Where to obtain, who usually has it |
|---|---|---|---|
| PowerShell 7.3 or later (`pwsh`) | The runtime. Windows PowerShell 5.1 is not supported. | Every mode | <https://github.com/PowerShell/PowerShell/releases>; on macOS `brew install --cask powershell`. |
| The package folder | `UAG-Automated-Deploy.ps1`, this guide, the workbook template and the short documents (`README.md`, `SECURITY.md`). | Every mode | The tool's GitHub repository: the zip of a release, or **Code**, **Download ZIP** (the same files); or the person or team distributing the tool. Verify `SHA256SUMS.txt` (section 15.6). |
| ImportExcel module | Reads `.xlsx` workbooks. Not needed with a `.csv`. | Every mode with an `.xlsx` workbook | `Install-Module ImportExcel -Scope CurrentUser` from the PowerShell Gallery. |
| Pester 5.5 or later | Runs the offline tests of the repository. Optional; no run needs it. | The offline tests of section 3.4 | The three `Install-Module` lines of section 3.4, in a clone of the repository (no download holds the tests). |
| Omnissa's deployment package | `uagdeploy.ps1` and `uagdeploy.psm1` of the same release as the OVA, in one folder. The script runs the first and never changes either. | `Deploy`, `Cycle` | The Omnissa download page of Unified Access Gateway, for the target release: the "PowerShell scripts" download (a zip holding `uagdeploy.ps1` and `uagdeploy.psm1`) and the VMware vSphere OVA, from one release. The UAG administrator who did the last manual upgrade usually has a copy. `-PackageRelease` is this release in `YY.MM` form, as in the OVA's file name: `euc-unified-access-gateway-26.09...ova` means `-PackageRelease 26.09`. |
| The UAG OVA | The appliance image of the target release (`euc-unified-access-gateway-<release>_OVF10.ova`), next to the deployment package or reachable from it. Each INI names it in `source`, or `-OvaPath` names it once for every row (a file, or an http(s) URL OVF Tool reads itself). | `Deploy`, `Cycle` | The same download; large, so copy it once to the deploying machine. |
| OVF Tool | Broadcom's command-line OVF deployer; `uagdeploy.ps1` calls it from one fixed place per operating system (section 3.5). On macOS the one-line edit of `$unixOvftoolPath` in `uagdeploy.ps1` (macOS protects `/usr/bin`, so no link can be made there); on Linux a link at `/usr/bin/ovftool` when the installer put the program elsewhere. | `Deploy`, `Cycle` | Broadcom's developer downloads; the vSphere team usually has the installer. |
| A browser | Chrome or Edge, for the SAML sign-in of appliances whose admin SAML is on; Chromium, Brave, Vivaldi, Opera and Arc work the same way. Firefox (with `geckodriver`) and Safari work too, with one browser per sign-in (section 7.5). | `AuthMode SAML` rows | Already present on an administrator's workstation. |
| A file dialog (optional) | The Browse window a path question opens on `?`. Built into Windows and macOS; on Linux the `zenity` program and a desktop session. Without it the path is typed. | The guided run (section 3.6) | The Linux distribution's package manager, for `zenity`. |

### 2.2 Files about the fleet

| Item | What it is | Needed for | Where to obtain, who usually has it |
|---|---|---|---|
| The workbook | One row per appliance: management name, label, environment, port, INI, enabled flag, authentication mode, identity-provider group, order, block label (`Pair`), new name, VM name (section 4). | Every mode | Built from `uags-template.xlsx` or `.csv` by the UAG administrator from the fleet inventory. |
| One deployment INI per replacement | The `[General]` block with the VM name, the OVA, the vCenter target, the datastore, the networks, the addresses, the DNS and NTP servers, the password policy, and one section per edge service. | `Deploy`, `Cycle`; optional for `Verify` (the intent of check 7) | The INI of the last deployment (the person who deployed the appliance), or the deployable INI `Export` writes (`export/<Name>/<host>-settings-<stamp>.ini`, with its side files), with the OVF keys filled in. The Admin UI's own export has every OVF key empty and quotes some values; it is a record, not a deployable file. |
| The side files an INI points at | PEM certificates and keys the module reads from disk, SAML metadata XML, `.pub` keys, PFX files. | `Deploy`, `Cycle` | `Export` writes the public ones next to the INI. PFX files with private keys come from the certificate team (below); keytabs from the Kerberos administrator. |
| The vSphere target details | vCenter name, datacenter, cluster or host, datastore, port group names, the vCenter folder above the datacenter when there is one, the VM name rule. | `Deploy`, `Cycle` | Since 0.10.0 the script reads them from the VM being replaced and fills the keys an INI lacks (section 11.1), so they are gathered by hand only for a replacement going somewhere else, for the vCenter folder above a datacenter (the API does not tell it), and with `-NoPlacementDiscovery`. The vSphere team has them; a name typed into an INI must match vCenter exactly (OVF Tool checks it; of these names the dry run checks the VM folder only, since 0.11.6). |
| Addresses and names for the replacements | ip0 (Internet), ip1 (management), ip2 (back end) as the deployment option needs, netmasks, gateway, DNS names, and the entries in DNS. | `Deploy`, `Cycle` | The network team or IPAM. Side by side the old appliance stays up, so the replacement needs its own addresses, and the dry run refuses reuse. In place (`-InPlace`) it takes the addresses of the old one. |
| The load balancer's health check | Which URL it probes (`/favicon.ico` by default; `healthCheckUrl` when set), and the fact it moves traffic on 200 versus 503. | `Verify`, `Cycle` | The load balancer administrator. The cycle's cut-over relies on it: no pool change is made by the script. |
| The allowed host header list | The names the appliance's admin interface answers to; the workbook's management name must be in it. | Every mode | The UAG administrator (Admin UI, System Configuration); the export shows it as `allowedHostHeaderValues` under `systemSettings`. |

### 2.3 Credentials and secrets

Nothing in this list goes into the workbook or an INI. The script asks once per run, or reads a
SecretManagement vault, and masks every value in its output.

| Item | What it is | Needed for | Where to obtain, who usually has it |
|---|---|---|---|
| The UAG local admin | The `admin` account with password login enabled on each existing appliance. | Every mode on existing appliances (`AuthMode` JWT or Basic) | The UAG administrator. An appliance whose admin SAML is on has this login disabled: use `AuthMode SAML` for it, or re-enable password login first. |
| An identity-provider login | A person able to sign in at the IdP the appliance's admin SAML trusts, in a browser on the deploying machine. | `AuthMode SAML` rows | The administrator running the script, with the role the IdP grants for the UAG admin application. |
| Root and admin passwords for the new appliances | Set at deployment through OVF properties; the admin one is used for the verification right after. | `Deploy`, `Cycle` | Chosen by the UAG administrator against the module's policy: root 6 or more characters (and the `passwordPolicy*` keys of the INI), admin 8 or more with a digit, an upper-case, a lower-case and one of `!@#$%^&*()`, no quote, backslash, backtick or whitespace. For a FIPS OVA the admin password has 14 characters or more, and the INI carries `adminPasswordPolicyMinLen=14` in `[General]`. Change them after the verification if they were temporary. |
| The UEM console service account | The password of the account named by `apiServerUsername` in each `[Airwatch*]` section, once per section kind. | `Deploy`, `Cycle` with UEM edge services | The Workspace ONE UEM administrator. A wrong password is a failed login on the tenant and can lock the service account: confirm it in the UEM console first. |
| The vCenter credential | An account able to deploy an OVF into the target folder, datastore and networks and to read the inventory (VM names, and for the placement discovery the datacenters, clusters, hosts, datastores and networks). With `-InPlace` it also shuts the old VM down and powers it off and on; with `-RenameOld` it renames it. Section 7.3 lists the rights by name. | `Deploy`, `Cycle`, check 1 of `Verify` | The vSphere team. Never inside the INI's `target=` (the dry run refuses a password there); the script hands it to OVF Tool at launch, through a launch copy of the INI (section 15.1). By default the vCenter certificate is not verified, so the credential is used on a trusted management network, or with `-VerifyVCenterCertificate` (section 7.1). |
| The Workspace ONE Intelligence credentials file | The file downloaded from the Intelligence console for a settings name; an INI section `[WorkspaceOneIntelligenceSettingsN]` points at it with `encodedCredentialsFile`. | `Deploy`, `Cycle` of an INI whose sections use Workspace ONE Intelligence (section 11.2) | The Workspace ONE Intelligence administrator. Without the file the Intelligence sections can be left out for the deployment (`-NoIntelligence`) and configured in the Admin UI afterwards. |
| PFX passwords, SNMP community, RADIUS shared secret, OIDC and outbound proxy secrets | Values the module asks for inside its own prompts when the INI uses the feature. | `Deploy`, `Cycle` | The owners of each system (certificate team, monitoring, RADIUS, IdP, proxy). The dry run lists which prompts a run will raise. They are typed in the console where the child runs: by default this console, one child at a time; with `-AllowChildPrompts` (Windows, `-ThrottleLimit` above 1) in each child's own window, one window per child (section 9.7). |
| A SecretManagement vault (optional) | The PowerShell SecretManagement module with a vault holding the credentials, for unattended runs (`-SecretName`, `-RootSecretName`, `-AdminSecretName`). | Unattended runs | The administrator running the script. A first vault, once per machine: `Install-Module Microsoft.PowerShell.SecretManagement, Microsoft.PowerShell.SecretStore -Scope CurrentUser`, then `Register-SecretVault -Name UagVault -ModuleName Microsoft.PowerShell.SecretStore -DefaultVault`, then `Set-Secret -Name uag-admin -Secret (Get-Credential admin)`. The run then takes `-SecretName uag-admin`. `-SecretName` needs a credential (user name and password); `-RootSecretName` and `-AdminSecretName` take a password or a credential. The SecretStore vault asks for its own password once per session; an unattended run unlocks it first (`Unlock-SecretStore`). |

### 2.4 Certificates and metadata

| Item | What it is | Needed for | Where to obtain, who usually has it |
|---|---|---|---|
| The Internet and Admin interface certificates | The two TLS certificates of each appliance, with their private keys, as PFX with a password. No export or import carries them: the appliance never returns a private key. | A replacement appliance (through the INI's `[SSLCert]` and `[SSLCertAdmin]` PFX pointers, full paths or paths relative to the deployment package folder; the PFX passwords are prompted, never written) or by hand in the Admin UI after the deploy | The certificate or PKI team, from the organization's certificate store. Plan the request early. |
| Trusted CA certificates and public certificates | Every public certificate the configuration references (the inventory). | Record and rebuild | `Export` writes one PEM per public certificate under `export/<Name>/`. |
| Identity-provider metadata (admin SAML and edge-service SAML) | The IdP's SAML metadata XML. Unified Access Gateway 26.06 to 26.09.0 ignore an IdP signing certificate marked CA:TRUE (a certificate authority certificate) for the admin SAML sign-in, and the admin login then fails. Omnissa Access tenants often sign with such a certificate. | Appliances with SAML | The Access or IdP administrator. Ask for metadata whose signing certificate is not a certificate authority (CA:FALSE) before the first deploy. When the identity provider cannot change its certificate soon, the script offers a re-wrapped copy as an interim measure (section 10.1). `Export` saves every uploaded IdP metadata document and the appliance's own IdP metadata, and warns about a CA:TRUE signing certificate in it. |
| Service-provider metadata | The SP metadata the appliance generates for an external host, to register at the IdP. | New SAML integrations | `Export -SamlSpHostName <host>` writes it; the IdP administrator registers it. |
| Keytabs | Kerberos keytabs for identity bridging. Never returned by the appliance. | A rebuilt appliance with identity bridging | The Active Directory or Kerberos administrator; uploaded by hand after the deploy. |

### 2.5 Other details

| Item | Why it matters |
|---|---|
| A maintenance window | `Import` restarts edge services on apply; `Cycle` moves traffic. `Export` and `Verify` read only. |
| A sacrificial appliance | The first `Import`, `Deploy` and `Cycle` of an organization run against an appliance nobody depends on, with its console reachable (the recovery `adminreset --adminSaml` runs there). |
| Network paths from the deploying machine | TCP 9443 to every management interface, TCP 443 to every Internet interface (the health URL), TCP 443 to vCenter, and whatever OVF Tool needs to the ESXi hosts. `Deploy` and `Cycle` also probe each INI address with ICMP and TCP 443 and 9443 (`-NoAddressProbe` turns this off). |
| The release of the package versus the OVA | `-PackageRelease` names the release of `uagdeploy.ps1`; an older OVA is refused, a newer one warned about. Keep the three (package, module, OVA) from one release. |
| The disclaimer | The script prints it at the top of every run. The administrator's organization accepts it by running the tool. |
| An unattended run (a scheduler, a pipeline) | With no console nothing is asked: every value comes from the command line, and a missing one is an error naming its parameter. `-NoGuide` gives the same on a console. An in-place cycle then declines every hard power-off unless `-ForcePowerOff` is given (section 9.9); an apply refuses a row whose child would ask for something (section 3.6); `-Force` skips the confirmation phrase; the credentials come from `-Credential`, `-VCenterCredential`, the password parameters or a vault. `pwsh -NonInteractive` counts as no console. |
| The vCenter release | vCenter 7 or 8. vCenter 6.5 to 6.7 is handled through its older API, not yet proven in a lab (section 7.2). |

## 3. Setting up

### 3.1 The folder

1. Unzip the package into a folder of the administrator's choice, for example `~/UAG-Automation-Tool/`.
   Nothing is installed system-wide.
2. On Windows, unblock the downloaded files once, in the tool's folder and in the deployment
   package's folder: `Get-ChildItem -Recurse | Unblock-File`. Windows marks every downloaded file as
   blocked, and a blocked `uagdeploy.ps1` fails inside the child.
3. Put Omnissa's deployment package and the OVA in their own folder, for example `~/uagdeploy-2609/`,
   with `uagdeploy.ps1`, `uagdeploy.psm1` and the OVA together. The children of a deploy run there, so
   relative file pointers in an INI resolve from it.
4. Make a folder for the INIs, for example `~/UAG-Automation-Tool/ini/`, and one for the run folders
   (the default is `~/UAG-Automation/runs/`; `-OutputRoot` changes it).

A layout which keeps the pieces apart:

```text
~/UAG-Automation-Tool/
    UAG-Automated-Deploy.ps1   README.md   SECURITY.md   CHANGELOG.md   LICENSE
    Getting-Started.pdf (and GETTING-STARTED.md)   NOT-YET-PROVEN.md
    SHA256SUMS.txt   uags-template.xlsx (and .csv)
    uags.xlsx                  (the fleet workbook, from uags-template.xlsx)
    ini/                       (one deployment INI per replacement, with its side files)
~/uagdeploy-2609/
    uagdeploy.ps1 uagdeploy.psm1 euc-unified-access-gateway-26.09.0.0-<build>_OVF10.ova
~/UAG-Automation/runs/         (one folder per run, created by the script)
```

Existing INIs may stay where they are. An administrator who already keeps deployment INIs in a folder
of their own (next to the deployment package, say) points `-IniFolder` at it, or writes full paths in
the `IniFile` column; nothing has to be copied into `ini/`. The relative file pointers inside such an
INI (the OVA in `source`, PFX files, metadata XML, PEM files) keep resolving from the deployment
package folder, as when `uagdeploy.ps1` runs by hand from there; full paths work from anywhere. Keep
one copy of the OVA, the one `source` names; a second copy elsewhere invites a stale-build mix-up.

### 3.2 First run of the script

Every command in this guide is typed at a PowerShell 7 prompt, never at the macOS or Linux shell and
never in Windows PowerShell 5.1. To open one:

- On Windows, open Windows Terminal and choose PowerShell (not Windows PowerShell), or type `pwsh` in
  any console.
- On macOS or Linux, open Terminal and type `pwsh`.

The prompt then starts with `PS`, for example `PS /Users/admin>`. `$PSVersionTable.PSVersion` shows
the version; it must read 7.3 or later. Then change to the tool's folder:
`Set-Location ~/UAG-Automation-Tool`.

```powershell
./UAG-Automated-Deploy.ps1 -Help
```

The disclaimer comes first, then the pages. Every line fits in 78 columns. If PowerShell refuses to run
the script, the file is still blocked (Windows) or the execution policy forbids local scripts; the
usual remedy is `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`. The script without any
parameter starts the guided run of section 3.6.

### 3.3 The module

```powershell
Install-Module ImportExcel -Scope CurrentUser   # .xlsx workbooks; a .csv needs nothing
```

### 3.4 The self-check

In the tool folder, this command compares every file with `SHA256SUMS.txt`:

```powershell
Get-Content ./SHA256SUMS.txt | ForEach-Object {
    $hash, $file = $_ -split '  ', 2
    $found = (Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash
    if ($found -ne $hash) { "differs: $file" }
}
```

Nothing printed means every file is there and as the list says. The list travels with the files, so
it finds a damaged or incomplete copy; it does not see a file added to the folder, and whoever
changes a file on purpose changes the list with it. Section 15.6 says how to prove where a copy
comes from, and has one more command, which names the files the list does not hold.

**The offline tests, for those who want them.** No run needs them, so since 0.11.22 no download
holds them. They are in a clone of the repository, and Pester runs them:

```powershell
git clone https://github.com/SquidlyMan/UAG-Automated-Upgrade.git
Set-Location ./UAG-Automated-Upgrade
Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser -Force -SkipPublisherCheck
Install-Module ImportExcel -Scope CurrentUser -Force
Install-Module PSScriptAnalyzer -Scope CurrentUser -Force
Invoke-Pester -Path ./tests
```

`-SkipPublisherCheck` is there for Windows, which brings an old Pester signed by another publisher:
without it the installation of Pester stops with an error.

Every web call of the tests is stubbed: nothing reaches an appliance, a UEM tenant or a vCenter. A
green run (`Failed: 0`) proves the PowerShell environment and the unmodified script. It takes about
half an hour. A few tests skip, since they need Omnissa's deployment package, which the repository
does not hold, or a tool the computer lacks; the skips are expected.

### 3.5 OVF Tool where uagdeploy.ps1 looks for it

`uagdeploy.ps1` (26.09) runs OVF Tool from one fixed place per operating system:

| System | Where `uagdeploy.ps1` looks | What to do |
|---|---|---|
| Windows | `C:\Program Files\VMware\VMware OVF Tool\ovftool.exe` | Install OVF Tool with its installer's default folder. |
| Linux | `/usr/bin/ovftool` | Install OVF Tool; when its installer puts the program elsewhere, create a link at this path. |
| macOS | `/usr/bin/ovftool` | The installer puts OVF Tool elsewhere, and macOS protects `/usr/bin`: no link can be made there. Edit the `$unixOvftoolPath` line of `uagdeploy.ps1` to the place of the installed `ovftool` (for example `$unixOvftoolPath="/usr/local/bin/ovftool"`). |

The dry run reads the path from the `uagdeploy.ps1` in use and says so when the file is not there.
`-VerifyOva` runs `ovftool --verifyOnly` on each OVA before anything starts, and so tells whether the
path is right.

### 3.6 The guided run

Started with no parameter at all in a console, the script walks through a run with one question at a
time. `Export` and `Verify` only read. A run which changes anything (`Import`, `Deploy`, `Cycle`)
first shows its plan as a dry run, and goes on only after the whole word `yes` and the confirmation
phrase.

```powershell
./UAG-Automated-Deploy.ps1
```

**How to answer.**

- Enter takes the value shown in square brackets.
- A list is numbered: type the number, or the name of the entry (`Cycle`).
- A question ending in `(Y/n)` or `(y/N)` takes `y` or `n`; Enter takes the capital letter.
- A question ending in `(yes/no)` takes the whole word only, because its answer starts or stops real
  work, or decides what a later run works from (the baseline of an export).
- A path question takes a typed path (with or without quotes; `~` and relative paths work; a path
  dragged into a macOS or Linux terminal works too), or `?` to open a Browse window: the file dialog
  of Windows or macOS, or `zenity` on a Linux desktop. Where no window can open (an SSH session, a
  Linux machine without `zenity`), one note says so and the path is typed. A Browse window left open
  for two minutes is closed and the question asked again. On Windows a typed path may hold
  `%USERPROFILE%` and other `%NAME%` references. A path which does not exist, or is a folder where a
  file is asked for, is explained in one line and asked again.

**The questions, in the order asked, and what each one means.**

| Question | What it means | Asked in, and its parameter |
|---|---|---|
| `What should this run do?` with the five modes as a list | The mode of section 1. `Export` and `Verify` only read; `Import`, `Deploy` and `Cycle` change things, after a dry run. Enter takes `Export`. | Every run; `-Mode` |
| `Workbook listing the appliances (.xlsx or .csv)` | The fleet workbook of section 4. Enter takes `uags.xlsx` (or `uags.csv`) of the current folder when one is there. | Every run; `-Workbook` |
| `Output folder of the run folders (created when missing)` | Where the run folders go. Enter takes `~/UAG-Automation`. | Every run; `-OutputRoot` |
| `Keep this export as the baseline of each appliance? (yes/no)` | Since 0.11.6. Whether the export of each appliance is also kept as its baseline, the export a later `Deploy` or `Cycle` row with a blank `IniFile` deploys from (section 4.5). The text before the question says what a baseline is and names the baseline folder. Only the whole word `yes` keeps it, and `no` does not; any other answer, Enter included, is asked again (`Type the whole word: yes or no.`). Not asked when `-NoIni`, `-Redact` or `-AdminUIINI` is given, since a baseline refuses them. | Export; `-SaveBaseline` |
| `Source of the import: a run folder, or a folder of <Name>.json files` | Where the saved configurations are: the run folder of an earlier `Export` (it holds `manifest.json`), or a folder with one `<Name>.json` per appliance. | Import; `-FromRun` or `-JsonFolder` |
| `Omnissa's uagdeploy.ps1 (uagdeploy.psm1 sits next to it)` | The deployment script of Omnissa's package (section 2.1). Enter takes the one found next to the script or in the current folder, when one is there. | Deploy and Cycle; `-UagDeployScript` |
| `OVA of the new appliances, a file or an http(s) URL (Enter keeps the source of each INI)` | The appliance image. One answer is used for every row; Enter alone keeps the `source` each INI names itself. | Deploy and Cycle; `-OvaPath` |
| `Folder of the deployment INI files the workbook names` | Where the files of the `IniFile` column are. Enter takes the workbook's folder. | Deploy and Cycle; Verify after the rows question, when a selected row names an `IniFile`; `-IniFolder` |
| `How are the appliances replaced?` with two entries, side by side and in place | The two upgrade options of section 9. Enter takes side by side. | Cycle; `-InPlace` |
| `Rename the old VMs? (y/N)` | Whether each old VM is renamed to `<its name>-old` before its shutdown, so the new VM may carry the old name (section 9.8). | Cycle, in place only; `-RenameOld` |
| `Import the export into each new appliance after its deploy? (y/N)` | Whether the configuration saved from the old appliance is put into the new one (section 9.5). | Cycle; `-ImportAfterDeploy` |
| `Print the retirement checklist for each old appliance at the end? (Y/n)` | Whether the by-hand steps for the old appliance are printed at the end. It only prints. | Cycle; `-RetireOld` |
| `Rows to run, as numbers (1-<n>) or names separated by commas, or pick for the picker of -Pick; Enter means every enabled row` | Which appliances of the workbook this run covers. The enabled rows are listed with their numbers first. With one enabled row there is no question. Since 0.11.9 exactly the rows chosen run, as with `-Pick`: a row sharing the INI of a row chosen does not join them (`-Only` matches a row by its `IniFile` too). | Every run; `-Only`, or `-Pick` |

**The run as one command line.** After the last answer the script prints the run it is about to
make, ready to copy:

```text
  To repeat this run without questions:
  ./UAG-Automated-Deploy.ps1 -Mode Cycle `
      -Workbook /home/admin/UAG-Automation-Tool/uags.xlsx `
      -UagDeployScript /home/admin/uagdeploy-2609/uagdeploy.ps1 -InPlace `
      -RenameOld -ImportAfterDeploy -RetireOld -Only UAG1,UAG3
  This line is the dry run: it shows the plan and changes nothing. Add -Apply
  to do the work.
```

The line never holds a password or a credential. A parameter which cannot be printed (a credential,
a table of passwords) is named in a note below the line, to be passed again in the same way; since
0.11.9 so is a vault name given on the command line (`-SecretName`, `-RootSecretName`,
`-AdminSecretName`), unless `-ShowSecretNames` is given. An answer equal to the default (the output
folder, the INI folder) is left out. The line is written for a PowerShell prompt. The rows chosen
at the rows question become `-Only <names>` when `-Only` with these names selects exactly the same
rows; else the line carries `-Pick`, and one note names the rows `-Only` would add (a row sharing
the INI of a row chosen), so a repeat asks for the rows again.

**The dry run, then one more question.** `Export` and `Verify` read only and start right after the
line. `Import`, `Deploy` and `Cycle` show their dry run first: the checks, the plan, what would
happen. Then:

```text
  Run it now? (yes/no):
```

The whole word `yes` goes on in the same process, exactly as a run with `-Apply`: the confirmation
phrase (`CYCLE 2`) follows as always, then the credentials, then the work. `no` ends the run as a
dry run: nothing was created and nothing was changed. Any other answer, Enter included, is asked
again (`Type the whole word: yes or no.`).

**What the walk does not ask.** Passwords and credentials keep their own prompts, once per run
(section 7). The questions of the dry run itself come later, when a row needs them: the OVA for a
row without a `source`, the vCenter for a row without a `target`, the placement of a new appliance
(section 11.1), the Workspace ONE Intelligence credentials file (section 11.2), the credential of
each vCenter Server when the INIs name several (section 7.4), the re-wrap of an identity-provider
signing certificate the appliance would refuse (section 10.1), and, during an apply, the question
before a hard power-off (in place, section 9.9) and the question after a browser sign-in nobody
finished (section 7.5). Their answers are not in the first printed line.

The walk asks nothing about the browser of the sign-ins: one browser for the whole run is a choice
for the administrator's own workstation (`-SharedBrowserProfile`, sections 7.5 and 15.9), not
offered unasked. Nor does it ask about the way into service of a `Deploy`: an apply asks its own
one question when a row boots quiesced (Step 3). `-BaselineFolder` has no question either: the
baseline goes into the folder `baseline` next to the workbook unless the parameter names another,
and the line before the baseline question names the folder.

Since 0.10.1 the walk prints the line a second time after the dry run, completed with the answers
which have a parameter:

- The heading names what was added:
  `With the answers of the dry run (-OvaPath, -VCenter), the same run without questions:`.
  When a repeat would still ask something, it ends `the same run; it still asks for ...:` and
  names it (the OVA, the placement, the datacenter folder).
- `-OvaPath` is added only when every row took the OVA answered at the question. `-OvaPath` replaces
  the `source` of every row, so when some INIs name a `source` of their own, a note names the rows
  and a repeat asks the OVA question again.
- The Workspace ONE Intelligence answers are printed as a table,
  `-IntelligenceCredentials @{ 'name' = 'path' }`, and `-NoIntelligence` is added for the names
  answered no. A table holding a user name or a password is left out and named in the note.
- The placement answers fill the prepared INI and have no parameter, so a note says a repeat asks
  them again unless the INI holds the keys.
- A `yes` at the re-wrap question (section 10.1) adds `-RepairIdpMetadata`.
- The answers about the credential of each vCenter Server (section 7.4) are never printed, and the
  second line does not mention them: a repeat on a console asks them again, and a repeat with no
  console needs `-VCenterCredentialByHost` added by hand.

`-DatacenterFolder` and `-ForcePowerOff` are added by hand when wanted. Parameters the walk has no
question for (`-PackageRelease`, `-OldVmSuffix`, `-ThrottleLimit` and the others of section 14) are
added to the printed line by hand.

**With parameters given.** A value given on the command line is never asked for. A run started with
parameters asks only for a value its mode needs and the command line lacks (the mode, the workbook,
the `uagdeploy.ps1`, and the questions of the dry run above). `-Guide` starts the whole walk even
with parameters given, for the values still missing.

**Without questions.** `-NoGuide` asks nothing: a missing value is an error naming its parameter,
as in every earlier version. A run with no console (a scheduler, a pipeline, redirected input,
`pwsh -NonInteractive`) behaves the same without the switch. A question which gets no usable answer
never repeats without end: it stops with a plain error when the input is closed, or after twenty
answers it cannot use. `-NoGuide` also turns off the two questions a run can ask in its middle:
the one before a hard power-off (section 9.9) and the one after a browser sign-in nobody finished
(section 7.5). Both are then answered with no.

**No console, and a child which would ask.** Some INIs make Omnissa's module ask a question inside
the child: an SNMP community name, a PFX password, a RADIUS or OIDC secret, the vCenter password of
`-OvfToolPrompts`. With no console nobody can answer it, and in place the old appliance would already
be down. So since 0.10.1 an apply with no console refuses each such row before anything starts
(`Pre-deployment checks failed:`, then `[<ini>] the child would ask for ..., and this session has no
console to answer at`). The one exception is a row whose child runs in a window of its own with
`-AllowChildPrompts` (Windows, `-ThrottleLimit` above 1). A dry run only warns.

### 3.7 The settings file: the defaults of a fleet

A fleet runs the script with the same paths and numbers again and again: the workbook, the folder of
the INI files, the `uagdeploy.ps1`, the output folder, the throttle, the names of the vault secrets.
Since 0.11.8 these can sit in one JSON file, `uad-settings.json` next to the script. The script reads
it at every run when it is there; `-SettingsFile <path>` names another file, `-NoSettingsFile` reads
none.

```json
{
  "Workbook": "uags.xlsx",
  "IniFolder": "ini",
  "UagDeployScript": "uagdeploy-2609/uagdeploy.ps1",
  "OutputRoot": "~/UAG-Automation",
  "ThrottleLimit": 2,
  "VCenter": "vcenter.example.com",
  "AdminSecretName": "uag-admin",
  "AdminUserSecretName": { "monitor1": "uag-monitor1" }
}
```

The rules, all checked before any work:

- Each key is the name of a parameter without its dash. The file holds paths (`Workbook`,
  `WorksheetName`, `OutputRoot`, `IniFolder`, `UagDeployScript`, `OvaPath`, `BaselineFolder`,
  `OvfToolPath`, `AuditLog`, `ErrorLog`, `BrowserProfileDir`), `VCenter` and `Browser` (a browser
  name or the path of the program, taken as written: a relative path there is not resolved from
  the folder of the file), whole numbers
  (`ThrottleLimit`, `TimeoutSec`, `ChildTimeoutMinutes`, `BootTimeoutMinutes`,
  `ShutdownWaitSeconds`, `DrainSeconds`, `CutoverWaitSeconds`, `ServiceWaitMinutes`,
  `VerifyPollSeconds`, `SignInAnswerMinutes`, `SettleTimeoutMinutes`, `SettleStableCount`,
  `SettlePollSeconds`) and the names of vault secrets (`SecretName`, `RootSecretName`,
  `AdminSecretName`, and `AdminUserSecretName` as an object of user names and secret names).
- Never a switch and never a secret. A key the script does not know (`Apply`, `Force`, any
  `-Allow` switch) stops the run, and so does a key naming a password, a secret, a token or a
  credential: the message names the key and never its value. A password belongs in the vault; the
  file names the secret.
- A number outside the range of its parameter, and a value of the wrong kind, stop the run too.
- A relative path resolves from the folder of the file, and `~` is the home folder.
- A parameter given on the command line wins. A resume takes the values of its run first, then the
  file, then the default. The workbook is one of them: since 0.11.22 a resume reads the workbook of
  its run, never another one the file names.
- A vault name of the file is read only where a row needs its secret, as a name the run folder
  records. One this computer cannot read is one note and the password question on a console; with
  nobody to ask the run stops and names the file. A name typed on the command line keeps the
  error of the vault.
- A value of the file prints no `[ignored]` note in a mode which does not read it: one file can
  hold the defaults of every mode.

The run lists every value the file gave under a heading `Defaults from <file>`; the name of a vault
secret reads `the vault secret (name hidden)`, and the table of the Admin UI users `the vault secrets
of the users: alice -> (name hidden)` (since 0.11.9; `-ShowSecretNames` prints the names). The guided run (section 3.6) offers the
values as the answers Enter takes. The run folder records the path of the file, never its content,
and `AuditLog`, `ErrorLog` and `OutputRoot` of the file as given ones, so a resume writes to the
same logs. A resume reads the file again (a value changed since applies to the rest of the run),
but only from a run folder restricted to the current user: from one on a share, reached through a
link or open to another account, one note says the recorded file is not read again, and the
resume reads `uad-settings.json` next to the script when it is there, as a new run does.

The settings file has not been used in a live run yet (`NOT-YET-PROVEN.md`).

## 4. The workbook

Copy `uags-template.xlsx` (or `uags-template.csv`) to `uags.xlsx`, replace the example rows with the
fleet and keep the header row as it is. The `README` sheet of the template carries the same text.

| Column | Meaning |
|---|---|
| `Fqdn` | Required. The name (or address) of the MANAGEMENT interface, the NIC answering on port 9443: `ip1` on a two- or three-NIC appliance, `ip0` on a single NIC. Never the Internet-facing name, never the back-end address. The name must be in the appliance's allowed host header list. In `Cycle`, the appliance being replaced. |
| `Name` | Required. The appliance label: the export folder, the state file and the import source are named after it. No two rows may give one file name: `uag/1` and `uag_1` do, and the plan refuses them (section 4.1). |
| `Environment` | Optional. Output subfolder for the export, lookup subfolder for a `-JsonFolder` import, a filter (`-Environment`, without regard to letter case). A blank cell reads `Default`, for the folder and, since 0.11.6, for the filter too: `-Environment Default` selects it. |
| `Port` | Optional. The admin port, 1-65535. Defaults to 9443. |
| `IniFile` | Optional. The kept deployment INI of the new appliance, a file name under `-IniFolder` (default: the workbook's folder) or a full path; several rows may name one INI (section 4.4). Blank in `Deploy` and `Cycle`: the row deploys from an export, its own or the one of the row `CloneFrom` names (section 4.5). In `Verify` the INI gives the intent of check 7; blank there means no intent. |
| `Enabled` | Required. `Y`, `Yes`, `True` or `1` runs the row; `N`, `No`, `False`, `0` or blank leaves it out (the run lists it); any other value or a missing column stops the run before anything is done. |
| `AuthMode` | Optional. `JWT` (default): the local admin password goes to the appliance once and a short-lived token is used afterwards. `Basic`: the password on every request. `SAML`: a browser login at the identity provider. |
| `IdpGroup` | Optional, SAML rows. Appliances sharing one identity provider: one browser login per group; the cookies of the first appliance are tried on the next one, a refusal means one more login. |
| `Order` | Optional. A whole number; rows run in ascending order, blank last, ties in sheet order. In `Cycle` the block whose rows carry the smallest `Order` runs first, and inside a block the rows follow their own `Order`. |
| `Pair` | Optional, `Cycle`. The name of a block: the rows sharing one `Pair` value are replaced together, in one block; blocks run one after the other. A row with a blank `Pair` is a block of its own. In an in-place run the rows of a block go down together (Windows, `-ThrottleLimit` above 1), so the two members of one load-balanced pair must carry two different values (section 9.6). |
| `NewName` | Optional. The VM name of the new appliance. Blank: the VM takes the `name=` of the `IniFile`. Filled with another name: `Deploy` and `Cycle` deploy the VM under it (the INI itself is never written; section 4.1), and `Verify` looks for the VM under it. At most 32 characters; letters, digits, `.`, `-`, `_` and spaces. |
| `[Section] key` | Optional, any number of columns. An override column: the header names a section and a key of the INI, for example `[General] ip0`. A filled cell sets this key for its row in `Deploy` and `Cycle` (the INI itself is never written), and `Verify` reads the INI with it; a blank cell leaves the value of the INI. Never for a password or a secret (section 4.4). |
| `CloneFrom` | Optional, `Deploy` and `Cycle`, read only when `IniFile` is blank. The `Name` of another row: this row deploys from the export of the named row, a new appliance made like a sibling (section 4.5). |
| `VmName` | Read by `Deploy` and `Cycle`; `Export`, `Verify` and `Import` ignore it. The vCenter name of the VM being replaced, when it differs from `Name`; blank means the VM is named like `Name`. Three uses. First, the placement: `Deploy` and `Cycle` read where this VM lives (datacenter, cluster, host, datastore, networks) to fill the vSphere keys an INI lacks (section 11.1); a VM not found only means nothing is copied. Second, `-InPlace`: the lookup happens for every selected row, and a row whose VM is not found, is powered off, or shares its name with another VM is refused, so the column is optional to fill in, never optional in effect. The in-place cycle shuts this VM down after the export and keeps it powered off as the rollback. The INI's `name=` must differ from it, unless the new VM goes to another VM folder than the old one (since 0.11.7, not yet proven in the lab; section 6.7) or `-RenameOld` renames the old VM first (the column then holds the name the VM carries before the rename; section 9.8) or `-AllowOverwrite` lets ovftool delete it (section 9.2). Third, since 0.11.6, the VMs a cycle keeps: side by side a new VM is never named like the `VmName` (else the `Name`) of its own row, in every cycle never like the one of another enabled row (under `-NoVCenterCheck` of any other row with a `Name`, enabled or not), and side by side the old VM found under this name in vCenter is never replaced, whatever the switches (section 6, choice 2). So the column holds the name vCenter shows. |

A selected row with a filled cell and a blank `Fqdn` stops the run with an error (since
0.11.22; before, one with a blank `IniFile` was left out without a word): fill the row, or delete it. A line with nothing in it is
passed over.

**A workbook saved as `.csv`.** In Excel the type to choose is "CSV UTF-8 (Comma delimited)"; the
plain "CSV" type loses every letter outside its code page. The line numbers in the messages of the
script count every line of the file, empty ones included, and blanks around a header are removed
(since 0.11.22).

Treat the workbook as internal: it reveals the host names, the identity-provider groups and the
block composition of the fleet. `-Only <names>` and `-Environment <names>` select rows for a run; both apply
before the `Enabled` column. `-Only` matches a row by its `Name`, its `Fqdn`, its `IniFile`, or the
`IniFile` name without its extension, without regard to letter case; a name matching no row is
warned about (`[warn] -Only '<name>' names no row of the workbook ...`).

### 4.1 The questions a first sheet raises

**Is `Name` the vCenter VM name?** No. `Name` is a label chosen by the administrator; nothing looks it
up in vCenter or on the appliance. It names the export folder `export/<Name>/`, the state file, the
import source and every console line of the row. The existing VM name (`UAG1`, `UAG2`) is the natural
choice for an appliance being exported or replaced. In `Deploy` and `Cycle` the VM name comes from the
`NewName` cell of the row, or from the INI's `name=` when the cell is blank; when `Name` differs from
the INI's `name=` and `NewName` is blank, the dry run prints a warning, not an error. The characters
`\ / : * ? " < > |` in a `Name` become `_` in file names. Two rows whose names then read the same
(`uag/1` and `uag_1`) would share one state file and one export folder, so the plan refuses them
since 0.11.22: `... give one file name ('<key>'), under which the run keeps the state and the files
of a row; rename one of them`. Two names differing in letter case alone (`UAG1` and `uag1`) are one
name: `Name 'uag1' is listed twice (row 2)`. One exception to "nothing looks it up": `Deploy` and `Cycle` look the
VM being replaced up in vCenter, by `VmName` when given, else by `Name`: to read its placement
(section 11.1), with `-InPlace` to shut it down, and since 0.11.6, in a side-by-side cycle, to keep
every new VM off the name of a VM the cycle keeps serving.

**When is `VmName` read?** By `Deploy` and `Cycle`; `Export`, `Verify` and `Import` never read the
column, whatever it holds. `Deploy` uses it for one thing: when an INI lacks a vSphere key, the VM
of this name (else of the row's `Name`) is the one whose placement is read and copied (section 11.1);
a VM not found there is no error. A side-by-side cycle uses it for the same, and since 0.11.6 for one
more: a new VM may not take this name (else the row's `Name`), and the VM vCenter holds under it is
the old appliance the cycle keeps serving, never replaced, `-AllowOverwrite` or not (section 6,
choice 2). A VM not found under the name is still no error; a running VM under the name of the new
VM is refused in any case, since the script cannot tell it from an old appliance. With `-InPlace`
the column decides more: every
selected row is looked up in vCenter before anything runs, by `VmName` when the cell is filled, else by
`Name`; the VM must exist and be powered on (a VM this run already shut down passes on a resume), exactly
one VM may carry the name, and the INI's `name=` must differ from it unless the new VM goes to
another VM folder (section 6.7), or `-RenameOld` or `-AllowOverwrite` is given; another VM under the new name which is not powered off is refused with
any switch (since 0.11.6). In every cycle no new VM may take the name in `VmName` (else `Name`) of
another enabled row, whatever the switches (since 0.11.6); a row whose INI targets another vCenter
Server takes no part, and under `-NoVCenterCheck` every row with a `Name` counts, enabled or not,
a row outside the run with the name of its own deployment too (its `NewName`, else `name=` of its
INI). A row failing the lookup is refused in the dry run. Fill the column when the
running VM is not named like the row's `Name`, as in a fleet whose labels carry a release suffix the VMs
do not. With `-RenameOld` the column keeps the old VM's own name, the one it carries before the rename;
once a run has recorded the VM, the script finds it by its vCenter id under whatever name it carries.

**Does `IniFile` need a path?** A bare file name is looked for under `-IniFolder` (default: the
workbook's folder); a relative subpath (`masters/UAG3.ini`) is joined to the same folder; a full path is
used as given. The `.ini` suffix may be left off. A space in the file or folder name needs nothing
special: no quotes in an Excel cell (quotes become part of the name, and the file is not found). In a
`.csv`, quotes belong to the CSV format itself and are needed only around a value holding a comma.

**Where does `IdpGroup` come from?** Nowhere: the administrator invents it. It is a label for "these
appliances trust the same identity provider", for example the IdP tenant's short name. Rows sharing
the label share one browser login; a row with a blank `IdpGroup` gets a login of its own. JWT and Basic
rows leave it blank.

**Does `NewName` override the INI?** Yes, since 0.10.7. Think of the INI as the recipe and of the
`NewName` cell as the label on the jar. Omnissa's `uagdeploy.ps1` names the VM after the `name=` of the
INI it is handed. When the `NewName` cell holds another name, the script hands it a copy of the INI
with this name in it (the prepared INI of section 11.1). The administrator's INI is never written.

| The `NewName` cell | The VM is named |
|---|---|
| Blank | After the `name=` of the INI. |
| The same as the `name=` of the INI | After it; nothing is changed. |
| Another name | After the cell. The dry run says so under `From the NewName column:`, with the line `name  <new name>  (the INI says <vm>)`. |

So one INI serves an appliance through many releases: the INI keeps `name=UAG1`, and the workbook says
`UAG1-2609` this year and `UAG1-2703` next year. Before 0.10.7 the two had to be equal, and a new VM
name meant a copy of the INI.

Three details:

- The rules of a VM name hold for the cell: 32 characters at most, and no quote, backtick or `$`. The
  dry run refuses a cell breaking them.
- Upper and lower case count: `uag1` in the cell and `UAG1` in the INI deploy a VM named `uag1`.
- `NewName` is the VM name in vCenter. It is not the `uagName` setting of the appliance, which stays
  as the INI (or the appliance itself) sets it.

### 4.2 From an export to a deployment INI

Since 0.11.0 the script does this itself: leave `IniFile` blank and the row deploys from its export
(section 4.5). The steps below are the same thing by hand, for an administrator who wants the INI as
a file of their own to read, change and keep.

Step 1 (`Export`, section 5) writes `export/<Name>/<host>-settings-<stamp>.ini` in its run folder.
Its OVF keys are empty. To deploy a replacement from it:

1. Copy the INI into the INI folder (for example `~/UAG-Automation-Tool/ini/`) under a plain name
   such as `UAG1-2609.ini`. Its side files may stay in the run folder: the pointers inside the INI
   are full paths to them. Keep the run folder until the replacement is in service.
2. Name the VM of the replacement, for example `UAG1-2609`: at most 32 characters, letters, digits,
   `.`, `-`, `_` and spaces only. Either write it into `name=` of `[General]`, or leave `name=` as it
   is and write it into the `NewName` cell of the row (step 6; section 4.1). In place the name must
   differ from the old VM's name, unless `-RenameOld` is given (section 9.8) or the new VM goes to
   another VM folder than the old one (section 6.7, not yet proven in the lab).
3. Side by side only: change `ip0`, `ip1` (and `ip2` on three NICs) and their DNS entries to the
   replacement's own addresses. In place: keep the addresses.
4. Leave `target`, `ds` and the `net...` keys empty: the script fills them from the old VM (section
   11.1). Leave `source` empty too: `-OvaPath` names the OVA. A value typed in stays as typed, but
   `-OvaPath` wins over `source`.
5. Name the two interface certificates: the PFX file of each in `pfxCerts` of `[SSLCert]` (the
   Internet interface) and of `[SSLCertAdmin]` (the Admin interface), as a full path or relative to
   the deployment package folder. An export never holds their private keys, and no import brings
   them: with these keys empty the new appliance comes up with self-signed certificates, and so it
   goes into service (section 2.4). The PFX passwords are asked for at the deployment.
6. In the workbook row, write the file name (`UAG1-2609.ini`) in `IniFile`, and the new VM name in
   `NewName` when the INI's `name=` is not this name already.
7. Run `Deploy` or `Cycle` without `-Apply` and read the `Prepared INI for <Name>` block and every
   warning of the dry run. An INI using Workspace ONE Intelligence needs its credentials file
   (section 11.2): an export never carries it.

### 4.3 One INI per appliance, kept across releases

Many administrators keep one deployment INI per appliance as the record of its settings, and use it
for every new deployment and every upgrade. Three things change from one release to the next: the
OVA, the name of the new VM, and sometimes where it runs. None of them needs a change of the INI.

| What changes | Where it is said | The INI |
|---|---|---|
| The OVA of the new release | `-OvaPath <file or URL>` on the command line, for every row | `source=` may stay empty, or hold an older OVA: the plan names each row whose own `source` is replaced. |
| The name of the new VM | The `NewName` cell of the row (section 4.1) | `name=` stays as it is. |
| The placement (vCenter, cluster, datastore, port groups) | Read from the VM being replaced (section 11.1) | `target`, `ds` and the `net...` keys may stay empty. A value typed in stays as typed. |

An upgrade of two appliances to a new release, with the INIs untouched:

| Fqdn | Name | IniFile | Enabled | Pair | NewName | VmName |
|---|---|---|---|---|---|---|
| `uag1-adm.example.test` | `UAG1` | `UAG1.ini` | `Y` | `A` | `UAG1-2609` | `UAG1-2606` |
| `uag2-adm.example.test` | `UAG2` | `UAG2.ini` | `Y` | `B` | `UAG2-2609` | `UAG2-2606` |

```powershell
./UAG-Automated-Deploy.ps1 -Mode Cycle -InPlace -Workbook ./uags.xlsx -IniFolder ./ini `
    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `
    -OvaPath ~/ova/euc-unified-access-gateway-26.09.0.0-12345678_OVF10.ova `
    -ImportAfterDeploy -RetireOld
```

The dry run shows, per row, `source: -OvaPath -> ...` and `name: the NewName column of the workbook
... -> UAG1-2609`. For the next release only two things change: the `-OvaPath` and the two columns
`NewName` and `VmName` (the VM deployed this time is the VM replaced next time).

**One workbook on two platforms.** The workbook holds no path of a machine when `IniFile` is a bare
file name: `-IniFolder`, `-UagDeployScript`, `-OvaPath` and `-OutputRoot` are given on the command
line of each machine. So the same workbook and the same INI folder, on a share both machines reach,
serve a run from macOS and a run from Windows. Two cautions: a path inside an INI (a certificate
file, a metadata file, a `source` typed in) is read on the machine running the script, so such a
path must exist there; and a run started on one machine is resumed on the same machine (the
run folder holds its own paths).

**The import and the INI.** With `-ImportAfterDeploy` the settings of the old appliance win over the
INI for nearly everything outside the network block (section 9.5). An administrator who keeps the
INI as the record either runs the cycle without `-ImportAfterDeploy`, so the new appliance is what
the INI says, or reads the list of section 9.5 and brings the INI and the appliance into line.

### 4.4 Override columns: one INI for several appliances

Two appliances of one kind have almost the same INI. Two Horizon appliances of one pool differ in a
few lines: their addresses, their names, and a few values carrying a name. Until 0.10.7 this meant
one INI file per appliance, each a copy of the other with a handful of lines changed by hand.

Think of a form letter. The letter is the INI: the same for everybody. The address label is the
workbook row: different for each. An override column is one field of the label.

**How it works.** Add a column to the `UAGs` sheet whose header is the section and the key of the
INI, written `[Section] key`:

| Header | A cell | What the row deploys |
|---|---|---|
| `[General] ip0` | `192.0.2.37` | `ip0=192.0.2.37` in `[General]` |
| `[General] uagName` | `uag7` | `uagName=uag7` in `[General]` |
| `[Horizon] blastExternalUrl` | `https://uag7.example.com:8443` | this key in `[Horizon]` |
| any | blank | nothing changes: the value of the INI stays |

- The header is the section in brackets, then the key, exactly as both are written in the INI.
- The INI file is never written. The value goes into the copy the script hands to `uagdeploy.ps1`
  (the prepared INI, section 11.1), and the dry run names every value under its column:
  `From the workbook column [General] ip0:`, then `ip0  192.0.2.37  (the INI says 192.0.2.10)`.
- A key the INI does not hold is added. A cell equal to the value of the INI changes nothing.
- A value a column sets is not looked up in vCenter: a column `[General] ds` names the datastore,
  and the placement of the old VM is read only for the keys still missing.

**Several new appliances from one INI.** Two rows may name the same INI. Each deploys it with its
own VM name (the `NewName` column) and its own values:

| Column | Row 1 | Row 2 |
|---|---|---|
| `Fqdn` | `uag7-adm.example.com` | `uag8-adm.example.com` |
| `Name` | `UAG7` | `UAG8` |
| `IniFile` | `horizon.ini` | `horizon.ini` |
| `Enabled` | `Y` | `Y` |
| `NewName` | `UAG7-2609` | `UAG8-2609` |
| `VmName` | `UAG1-2609` | `UAG1-2609` |
| `[General] ip0` | `192.0.2.37` | `192.0.2.38` |
| `[General] ip1` | `198.51.100.37` | `198.51.100.38` |
| `[General] uagName` | `uag7` | `uag8` |

```powershell
./UAG-Automated-Deploy.ps1 -Mode Deploy -Workbook ./uags.xlsx -IniFolder ./ini `
    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `
    -OvaPath ~/ova/euc-unified-access-gateway-26.09.0.0-12345678_OVF10.ova
```

- `Fqdn` is the management name of the NEW appliance: the verification signs in there.
- `VmName` names a VM which already runs where the new ones should go. When the INI lacks `target`,
  `ds` or a network key, its placement is copied (section 11.1). Leave it blank when the INI holds
  these keys.
- `-OvaPath` names the OVA for every row.
- The dry run stops when two rows would deploy one VM name or one address, and names both:
  `address 192.0.2.10 is used by horizon.ini (row UAG7) ip0, horizon.ini (row UAG8) ip0`.

**What to give each appliance.** The script changes only what a column says. Everything else is the
template's, the template's own names included. Before the first `-Apply`, look through the template
for every value holding the name or an address of one appliance, and give each a column. For a
Horizon appliance these are usually:

| Column | Why |
|---|---|
| `[General] ip0`, `[General] ip1` (and `ip2` with three NICs) | The addresses. |
| `[General] uagName` | The name the appliance gives itself. Letters, digits and `-`; no underscore. |
| `[Horizon] blastExternalUrl`, `[Horizon] tunnelExternalUrl`, `[Horizon] pcoipExternalUrl` | The addresses clients are sent to, when they name one appliance and not the load balancer. |
| `[General] allowedHostHeaderValues` | When the template lists the names of one appliance there. |
| `[SSLCert] pfxCerts`, `[SSLCertAdmin] pfxCerts` (or `pemCerts` and `pemPrivKey`) | The certificate files, when each appliance has its own. A full path, or a path relative to the `uagdeploy` folder, as in an INI. |

**What a column may never hold.** A password or a secret. The workbook is a file many people open;
a password in it is a password given away. A column whose key holds a secret (a key ending in
`password`, `secret`, `passphrase` or `pwd`, `accessKey`, `communityName`) stops the dry run, and
the cell is shown nowhere. The script asks for each password once, or reads it from a vault
(section 7). Also refused: `[General] name` (the `NewName` column names the VM), a `target` cell
with a password in it, a `source` URL with a user name before its host, a cell with a line break,
and two columns naming one key.

**The other modes.** `Verify` reads the INI with the columns applied, so its checks compare against
what the row deployed. `Export` and `Import` read no INI and say so in one note.

Override columns and one INI for several rows have not been used in a live deployment yet
(`NOT-YET-PROVEN.md`): the first one is a test appliance, not the fleet.

### 4.5 Deploying from an export: no INI file at all

The settings of an appliance already exist: on the appliance itself. Until 0.10.8 somebody still had
to turn them into an INI file by hand. Since 0.11.0 the script reads them from an export.

Think of a house key. To get a second key, nobody describes the key on paper: the locksmith copies
the key in hand. The export is the key in hand, and the baseline is the drawer where a known good
copy is kept.

**Not yet proven in the lab:** no appliance has booted from the INI of an export yet
(`NOT-YET-PROVEN.md`). The first one is a new appliance nobody depends on, every check of its
verification read, before a fleet is replaced this way.

**Step 1: save a baseline, once.**

```powershell
./UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx -SaveBaseline
```

This is the export of Step 1 of section 5, with one more thing: the export of each appliance is also
copied into a folder named `baseline` next to the workbook, one sub-folder per row. The console ends
with `Baselines (-SaveBaseline), under <folder>:` and one line per row.

**Step 2: leave `IniFile` blank.** The row then deploys from its baseline:

| Fqdn | Name | IniFile | Enabled | Pair | NewName | VmName |
|---|---|---|---|---|---|---|
| `uag1-adm.example.test` | `UAG1` | | `Y` | `A` | `UAG1-2609` | `UAG1-2606` |
| `uag2-adm.example.test` | `UAG2` | | `Y` | `B` | `UAG2-2609` | `UAG2-2606` |

```powershell
./UAG-Automated-Deploy.ps1 -Mode Cycle -InPlace -Workbook ./uags.xlsx `
    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `
    -OvaPath ~/ova/euc-unified-access-gateway-26.09.0.0-12345678_OVF10.ova `
    -ImportAfterDeploy -RetireOld
```

The dry run says where each row takes its settings from, `[note] deploys from the baseline of UAG1
(saved 2026-11-22 09:00): ...`, and signs in to no appliance for it: it reads the files of the
baseline.

**Where each piece of the new appliance comes from:**

| Piece | Comes from |
|---|---|
| The settings (system settings, edge services, SAML metadata, Kerberos realms, SNMP, syslog) | The baseline of the row. |
| The OVA | `-OvaPath`. |
| The vCenter, the cluster, the datastore, the port groups | The VM being replaced (`VmName`, else `Name`), read from vCenter (section 11.1). |
| The VM name | The `NewName` cell (section 4.1). |
| A value this appliance has for itself | An override column (section 4.4). |
| The two interface certificates | NOT from the export: an appliance never gives away a private key. Name the files with the columns `[SSLCert] pfxCerts` and `[SSLCertAdmin] pfxCerts` (or `pemCerts` and `pemPrivKey`), or set them in the Admin UI afterwards. Without either, the new appliance makes its own self-signed certificates, and the dry run warns. |
| Authentication methods, JWT, outbound proxy, endpoint compliance, Workspace ONE Intelligence and OIDC settings | NOT in the INI of an export. A cycle brings them with `-ImportAfterDeploy`; the dry run warns for a run without it. |
| Passwords and secrets (UEM, RADIUS, PFX passwords, keytabs) | NOT from the export: the appliance masks them. The script asks, as always. |

**A new appliance like a sibling: `CloneFrom`.** A row for an appliance which does not exist yet names
a sibling in `CloneFrom`. It deploys from the baseline of the sibling, with its own VM name, its own
addresses and its own names:

| Column | The row |
|---|---|
| `Fqdn` | `uag7-adm.example.com` |
| `Name` | `UAG7` |
| `IniFile` | (blank) |
| `CloneFrom` | `UAG1` |
| `NewName` | `UAG7-2609` |
| `VmName` | `UAG1-2609` |
| `[General] ip0` | `192.0.2.37` |
| `[General] ip1` | `198.51.100.37` |
| `[General] uagName` | `uag7` |

Use `-Mode Deploy` for it: nothing is being replaced. `VmName` names the running VM of the sibling,
whose placement is copied. Section 4.4 lists the values to give each appliance; a clone left on the
addresses of its sibling stops the dry run.

**The rules of the baseline, in plain words.**

- Only `-Mode Export -SaveBaseline` writes a baseline. A deployment, a cycle and a plain export
  never change it. So the baseline is what somebody chose to keep, not whatever ran last.
- Saving again keeps the baseline before, once, as `<Name>.previous`.
- A baseline is never saved over the one of another row, and never deployed as it (since 0.11.22):
  two names such as `uag/1` and `uag_1` give one folder, and a row named `UAG1.previous` has the
  folder kept for `UAG1`. The run names both rows and leaves the folders as they are.
- An incomplete export never replaces a baseline (since 0.11.22): when a part of the export could
  not be read, the baseline before stays as it is, and the script names the part. Run the export
  again once the cause is gone. A run folder with such an export is passed over the same way when a
  row looks for its source.
- An export made before 0.11.22 lacks the OS compliance (STIG) mode (`[General] dsComplianceOS`)
  and holds `ipMode2` and the IPv6 prefix keys in a form the module does not read. For an appliance
  using one of these, save the baseline once more before deploying from it.
- An export carries no advanced feature somebody switched on at the console of the appliance
  (`adminreset --advancedFeature`); a warning names them. Switch them on again on the replacement.
- `-BaselineFolder <folder>` names another folder. Next to a workbook on a share, every machine
  reads the same baseline; the files it points at are found inside the folder itself, on Windows
  and on macOS alike. A file an override column names is used as named, never swapped for a file
  of the baseline.
- A row with no baseline yet takes the newest export of the row in a run folder under
  `-OutputRoot`, and says so. Since 0.11.6 only an export fit to deploy from counts: the script
  reads the records of each run folder first (its `manifest.json` and the state file of the row)
  and passes over a run folder whose export was made with `-Redact` (secrets read `[REDACTED]`) or
  `-AdminUIINI` (empty OVF keys, values in quotes), whose export of the row did not complete, or
  whose records cannot tell (a folder copied by hand). One note names each run folder passed over,
  `[note] run folder <run> is passed over: <why>`. The export of a cycle counts: a cycle exports
  with neither switch. With none left, the dry run stops, counts the run folders passed over, and
  names the command of step 1. A `-Resume` reads only the run folders started before the run it
  resumes: a cycle exports each old appliance itself, and its own export is the record and the
  rollback, never the source of its deployment. Since 0.11.6 "before" goes by the start each
  `manifest.json` records, so a run folder copied, renamed or written from another time zone is
  placed by when it ran, not by its name; only where a manifest records no start are the names
  compared. When the only exports left started at or after the run being resumed, the resume stops
  and counts them: `IniFile is blank and no export of <Name> from before the run being resumed was
  found: ... <n> run folder(s) under <folder> holding an export of it started at or after the run
  being resumed and were not read (a resume deploys from what its dry run could read). ...`.
- On a resume, a row whose source is no longer found (its kept INI deleted, or the export its dry
  run read gone) deploys the INI its run prepared, when the run folder holds exactly one for the
  row, with one note: `[note] the source of <Name> is no longer found (<why>); this resume deploys
  the INI its run prepared: <path>`. With no prepared INI, or several, the error of the source
  stands. The prepared INI of a row deployed from an export points at the side files of the export
  (certificates, metadata, SSH keys), which stay in the run folder or the baseline the export came
  from: with this folder deleted too, the dry run of the resume stops at each side file it cannot
  find (not proven in the lab).
- A baseline holds the whole configuration of an appliance: host names, addresses, back-end URLs,
  public certificates. No password, no private key. Treat the folder as the workbook: internal.
- `-SaveBaseline` cannot be combined with `-NoIni`, `-Redact` or `-AdminUIINI`: a baseline has to
  be the complete export.

**Which is right for a row: a kept INI or the export?** Both work, and one workbook may mix them.

| | A kept INI (`IniFile` filled) | The export (`IniFile` blank) |
|---|---|---|
| The settings come from | A file the administrator wrote and keeps | What runs on the appliance, as saved in the baseline |
| A change is made | In the file, before the deployment | On the appliance, then `-Mode Export -SaveBaseline` |
| Good when | The INI files are the record of the fleet, kept and reviewed | The appliances are the record, changed in the Admin UI |
| Carries every setting | What the file holds | The system settings and edge services; the rest comes with `-ImportAfterDeploy` |

**After a cycle.** The rows now reach the new appliances. Run `-Mode Export -SaveBaseline` once more,
so the next upgrade starts from what this one left.

### 4.6 Picking the rows (`-Pick`)

`-Pick` lists the rows the workbook, `-Environment` and the `Enabled` column selected, and runs
exactly the rows the administrator marks. A row sharing the INI of a marked row is not pulled in,
as the matching of `-Only` by `IniFile` would pull it in. A new run records the `Name`s of the rows
marked as `-Only`, and its resume reads them back by `Name` alone. The list is the terminal grid of the module `Microsoft.PowerShell.ConsoleGuiTools`
when it is installed; the script never installs it:

```powershell
Install-Module Microsoft.PowerShell.ConsoleGuiTools -Scope CurrentUser
```

In the grid the space bar marks a row and Enter ends the choice. Without the module the rows are a
numbered list in the console, which takes `1,3-5`, `2 4` or `all`; Enter alone picks none. Nothing
picked ends the run with exit code 2. A resume lists the rows of its run. `-Pick` needs a console
and stops before any work with `-Only`, with `-NoGuide` or under a scheduler. The rows question of
the guided run takes `pick` to open the same picker; with `-Guide -Pick` the walk asks no rows
question, since the picker comes after it.

`-Pick` has not been used in a live run yet (`NOT-YET-PROVEN.md`); the plan names the rows it
took, and it is read before `-Apply`.

## 5. The flow, step by step

Each step below says the command, what the console shows, what lands on disk, and where the step
stops on its own. Run the steps in this order on a sacrificial appliance before the fleet.

Every command of this section runs at a PowerShell 7 prompt in the tool's folder (section 3.2), where
`UAG-Automated-Deploy.ps1` and `uags.xlsx` sit: `Set-Location ~/UAG-Automation-Tool` first. The
relative paths `./uags.xlsx` and `./ini` start there.

A first day in the lab, in five runs:

1. `Export` (step 1) of the appliances signed in with the local admin. Reads only.
2. `Export` again for the rows with `AuthMode SAML`, at a desk with a browser. Reads only.
3. `Deploy` without `-Apply` (step 3) over the existing INIs. This dry run tests the INI rules and
   the vCenter lookup. Here a refusal of a row whose VM already exists is the expected result: it
   proves the overwrite guard works.
4. Write one replacement INI from an export (section 4.2), then `Cycle` without `-Apply` (step 5)
   on one sacrificial appliance. Read the plan.
5. The same `Cycle` with `-Apply`. This is the first run which changes anything.

**How a run looks on the console.** Since 0.10.3 every run prints in the same form, whatever the
mode:

- **Sections.** The output comes in sections. A section is a blank line, a title and a rule under
  it. In their order: `Run settings`, `Workbook`, the checks (`INI checks` in `Deploy` and `Cycle`,
  `File checks` in `Import`, `Row checks` in `Export` and `Verify`), `Rows`, `vCenter`, `Address
  probes`, `Validation`, `Plan`, `What happens`, then `Dry run` or `Confirmation`, `Credentials`,
  `Run folder`, `Sign-ins`, the work itself (`Export`, `Verification`, `Import`, `Deployment`, or
  one section per block of a cycle), `Results`, `Next steps`, and `What failed` when a row is not
  done. A section with nothing to say is left out.
- **Tags.** A line which matters starts with a tag: `[ok]`, `[warn]`, `[note]`, `[FAILED]`,
  `[action needed]`, `[resume]`. A long line continues under its own text, so the tag stands
  clear.
- **A warning said once.** A warning several rows share is printed once, under a heading naming
  the rows. The sheet row of each appliance is the first column of the `Rows` table.
- **Tables and lists.** The facts of each row stand in a table, one line per row. The steps of a
  cycle are a numbered list. In a window too narrow for a table, the table is printed stacked: one
  `Heading : value` line per column, a blank line between two rows. Nothing is cut either way.
- **A heading per step.** During the work, each step of each row has a heading of its own, for
  example `[1/4] UAG5  export`. `[1/4]` is the row's place in the run: the first of four.
- **Short paths.** The run folder is named once (`Run folder: <path>`); the files of a row are then
  given by their path under it, for example `export/UAG5/...`.

Two sections of a dry run, as an example (an in-place cycle of four rows; the names are examples,
and `...` marks lines left out here):

```text
  INI checks
  ----------------------------------------------------------------------------
  vCenter login: vcenter.example.test:443 (user 'administrator@vsphere.local')

  All 4 rows (UAG5, UAG6, UAG7, UAG8)
    [note] line 16: quiesceMode=true: the 26.09 package honors it and the
           appliance boots quiesced; the cycle puts it into
           service after its checks
    ...

  UAG7, UAG8
    [warn] line 34: [AirwatchTunnelGateway] apiServerPassword holds a
           credential-like value (hidden); prefer the module's prompts or the
           -aw*Pwd parameters, and rotate it if this file was shared
  ...

  vCenter
  ----------------------------------------------------------------------------
  Name  New VM   Name free  Old VM       Old VM state
  ----  -------  ---------  -----------  ------------
  UAG5  UAG5NEW  yes        UAG5 (vm-5)  POWERED_ON
  UAG6  UAG6NEW  yes        UAG6 (vm-6)  POWERED_ON
  UAG7  UAG7NEW  yes        UAG7 (vm-7)  POWERED_ON
  UAG8  UAG8NEW  yes        UAG8 (vm-8)  POWERED_ON

  vCenter: vcenter.example.test
  Name free: yes when no VM in the folder the new VM goes to holds its name.
  Old VM: the VM of the appliance being replaced; one powered on is shut down
          after its export.
```

The whole text of an apply is also kept in the run folder as `console.log`, without the colors
(Step 6).

### Step 1. Export the running fleet

```powershell
./UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx -ThrottleLimit 1
```

What to expect: the disclaimer; the notes on ignored or conflicting switches; the appliance table;
one prompt for the UAG local admin (or none with `-Credential` or `-SecretName`); for SAML rows, the
browser sign-ins before any work, by default each in a browser of its own, and with
`-SharedBrowserProfile` all in one browser window which stays open until the run ends
(section 7.5); then, per appliance, a heading such as
`[1/4] UAG1  export  (uag1-adm.example.test:9443)`, `authenticated (JWT)`, the files written, and a
line per side file; last the `Results` table, the figures under `Done.` and the run folder with its
three records (Step 6). `-ThrottleLimit 1` keeps the output readable on a first run; the default 4
exports four appliances at a time, SAML rows included. With `-SaveBaseline` the export of each
appliance is also saved as its baseline, the copy a row with a blank `IniFile` deploys from
(section 4.5).

When the admin interface of an appliance presents a certificate the deploying machine does not trust
(a self-signed certificate, or one signed by a private authority), the export fails with a
certificate error. Add `-SkipCertificateCheck` for such a run, on a trusted management network only
(section 15.3), or install the authority's root certificate on the machine.

`<stamp>` is the start time of the run, `yyyyMMdd-HHmmss`. The run folder of an export started on
18 November 2026 at 14:30:05 is `~/UAG-Automation/runs/20261118-143005-export`.
`Get-ChildItem ~/UAG-Automation/runs | Sort-Object Name` lists the runs, newest last.

On disk: `<OutputRoot>/runs/<stamp>-export/export/<Name>/` with `<host>-settings-<stamp>.json` (the
settings aggregate), `<host>-settings-<stamp>.ini` (the deployable INI, OVF keys left for the
administrator to fill) and its side files `<host>-settings-<stamp>-<Section>-<key>.<ext>`, the two
interface certificate chains `<host>-<Interface>-<stamp>.pem`, one PEM per public certificate of the
inventory, every SAML metadata document `<host>-SAML-<kind>-<name>-<stamp>.xml`, the auth-method
objects `<host>-authmethod-<method>-<stamp>.json`, and the appliance's own Admin UI INI
`<Name>.adminui-export.ini` as a record. Never a private key or PFX. The pointers inside the exported
INI are full paths into this folder, so the INI works where it lies; an administrator who moves it
moves the side files with it and edits the pointers.

Stops on its own when: a row's `Enabled` cell holds an unknown value (the whole run stops before any
work); an appliance refuses the login (the row is `FAILED`, the next one runs); the answer is a login
page or a redirect (the guard refuses it, the row is `FAILED`). A side read failing for a reason
other than "not found" (the `ssh*` keys, an auth-method object, a metadata document) does not stop
the row: it is a counted `[warn]` naming the part missing from the backup. In a cycle whose import
needs the part, or whose old VM OVF Tool deletes, it stops the row before anything is changed. Since
0.11.22 the warnings of an export stand in `errors.log` too, and `-SaveBaseline` keeps the baseline before in
place of such an export (section 4.5).

`-Redact` replaces the value of every secret key with `[REDACTED]` in the JSON, the INI and its side
files, inside nested objects too (since 0.11.22), and hides the user name and password of every URL
in all of them. Each JSON file carries the mark `redactedExport`, and `-Mode Import` refuses such a
file, or its run folder, before anything is sent.

When an exported IdP metadata document carries a signing certificate marked CA:TRUE, the export
says so at its end. With `-RepairIdpMetadata`, or a yes at its one question on a console, it writes
a re-wrapped copy next to the document (section 10.1). The exported files themselves stay as the
appliance holds them.

### Step 2. Verify the fleet

```powershell
./UAG-Automated-Deploy.ps1 -Mode Verify -Workbook ./uags.xlsx -IniFolder ./ini
```

What to expect: per appliance, the intent line (which INI, which services, which release), then the
seven checks with `[ok]`, `[FAILED]`, `[reported]` or `[not run]`. An appliance with no `[FAILED]`
check is verified: the `Results` table shows its step `verify` as `ok` (else `failed`), and its
state file reads `verified`. A check without an intent (no `IniFile` on the row, no
`-ExpectRelease`) is reported, never failed. `-VCenterCredential` adds check 1 (the VM in vCenter);
`-NoVCenterCheck` leaves it out. Check 1 talks to vCenter under the certificate default of section
7.1, and the run says so in one note. The run
logs in once to each vCenter its INIs name, before the first appliance. A refused login is not sent
again: check 1 of every row on this vCenter fails with `not run: the vCenter login to <host> was
refused once ...`. Two or more VMs under the INI's name fail check 1 as ambiguous, with their ids,
unless the VM folder the INI names (else the top level of the datacenter of its `target`) holds
exactly one of them: this one is checked, `(<id>, the one of them in <folder>)` (since 0.11.7; one
VM of the name is checked wherever it sits, as before).

Started without `-IniFolder` through the guided run, `Verify` asks for the folder of the INI files
after the rows question, when a selected row names an `IniFile`.

`Verify` reads the INI the workbook names. For a row whose `source` or `target` the script filled
at deploy time (section 11.1) this INI lacks them: add `-ExpectRelease 26.09` so check 3 has a
release to compare, and expect check 1 as `[not run]`, since the INI names no vCenter.

**A fleet in service whose INIs say `quiesceMode=true` (since 0.11.2).** Such an INI says how the
appliance boots: quiesced, out of the load balancer's pool, until somebody lets it in. It does
not say how the appliance is meant to stay. A plain `Verify` follows the INI, so for an appliance
in service it fails check 5 (`quiesceMode=false, intended true`). Add `-InService`:

```powershell
./UAG-Automated-Deploy.ps1 -Mode Verify -Workbook ./uags.xlsx -IniFolder ./ini -InService
```

Every appliance is then expected in service: check 5 expects `quiesceMode=false`, check 6 expects
200 from the health URL, and check 7 compares every key of the INI but `quiesceMode`. A quiesced
appliance fails such a run (`quiesceMode=true, intended false`). `Verify` changes nothing either
way; to put a deployed appliance into service, see Step 3, "Into service".

On disk: `verify/<Name>/` with `stats-1.xml`, `stats-2.xml`, `quiesce.txt`, `health.txt`,
`config-check.json` (every key compared) and `checks.json`.

### Step 3. Deploy the replacements

The vCenter credential is captured once per PowerShell session and handed to every command below as
`$vc`:

```powershell
$vc = Get-Credential -Message 'vCenter account for the UAG deployments'
```

The user name is written in full, for example `svc-uagdeploy@vsphere.local`. The variable lives until
the PowerShell window closes; a new window needs the line again. Without `-VCenterCredential` the
script asks for the credential itself.

Dry run first, always:

```powershell
./UAG-Automated-Deploy.ps1 -Mode Deploy -Workbook ./uags.xlsx -IniFolder ./ini `
    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 -PackageRelease 26.09 `
    -VCenterCredential $vc
```

What to expect from the dry run, in this order:

1. The note on the vCenter certificate (`[note] vCenter certificate not verified (the default): ...`,
   section 7.1), and on macOS the note on the OVF Tool path.
2. Before the first vCenter login, the vCenter servers the credential goes to, with the user name:
   `vCenter login: vc.example.test:443 (user 'svc-uagdeploy@vsphere.local')`.
3. For an INI lacking vSphere keys: the placement of the VM being replaced, read from vCenter, with
   one question on a console (section 11.1). The vCenter credential is asked for here when
   `-VCenterCredential` was not given.
4. Every INI checked against the layouts known to fail (section 11): the warnings under `INI
   checks`, grouped by the rows sharing them. Then two tables. `vCenter` says for each row whether
   the name of its new VM is free in the VM folder the new VM goes to (`Name free: yes when no VM
   in the folder the new VM goes to holds its name.`). Since 0.11.7 a VM of the name in another
   folder reads `yes (N elsewhere)`, with one line naming each such VM, none of them replaced
   (section 6, "One rule on names"). Since 0.11.6 one line under it names each VM folder an INI
   or a column names, once vCenter
   was found to hold it: `VM folder: 'UAG/Prod' ([General] folder) exists in datacenter 'DC1' of
   vCenter vc.example.test (row UAG3)`; a folder vCenter does not hold stops the dry run there.
   `Address probes` says what answers on each address of the INI (`no answer (ICMP, TCP 443,
   TCP 9443)` is the good answer for a new address).
5. `Validation passed for <n> INI file(s):`, then the plan table: name, INI file, VM, deployment
   option, address, and where the appliance will be verified.
6. Per row with a filled key: `Prepared INI for <Name>: <n> keys set`, then the keys in groups by
   where each value came from (`From the NewName column:`, `From VM <name> (...):`), key and value
   in two columns (section 11.1).
7. The prompts the child will still raise, the UEM sections in use, and whether the children run one
   after the other or in separate windows (section 9.6).
8. `DRY RUN: nothing was created.` No run folder and no prepared INI is written.

A fresh appliance presents a self-signed admin certificate, so `-SkipCertificateCheck` is needed for
the apply until the certificate is replaced. The switch covers the calls to the appliances only; the
vCenter certificate has its own default and its own switch, `-VerifyVCenterCertificate` (section 7.1).

Apply:

```powershell
./UAG-Automated-Deploy.ps1 -Mode Deploy -Workbook ./uags.xlsx -IniFolder ./ini `
    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 -PackageRelease 26.09 `
    -VCenterCredential $vc -SkipCertificateCheck -Apply
```

What to expect: the same checks; under `Confirmation`, `About to deploy <n> UAG VM(s):` with the VM
names, then the confirmation phrase `DEPLOY <n>` (every prompt for the keyboard is bold
purple, the typed entry green, `-NoColor` turns every color off; OVF Tool's progress lines update in place), then the credentials once
(root and admin for the new appliances, twice each, the UEM console password per section kind, the vCenter password when no
`-VCenterCredential`), `Passwords captured once (...)`; the run folder; per appliance a heading
(`[1/2] UAG3  deploy and verification`, with the INI and the VM behind it), the child's own output under a
transcript (`uagdeploy.ps1` prints its progress and OVF Tool's; in this console the child is a
process of its own with the keyboard as its input, so a prompt of the module shows before its answer
is typed), the verdict `[OvfDeployed] <vm>`,
`waiting for the admin API at https://<management address>:9443 (up to 20 min; the first boot applies
the INI)...`, `admin API up after <n> s`, then the seven checks and `[verified] <vm>` or `[FAILED]`.
When the INI turns admin SAML on (`[adminSAMLSettings] enable=true`), the local admin is off from the
first boot: the script waits for the admin service without a login (`admin service up, redirects to the
SAML login`), opens one browser login on the new appliance and reuses it for every later step of the
row, so the identity provider must already know the new appliance's admin host as a service provider.

**Where this sign-in opens (since 0.10.6).** An appliance tells the identity provider who it is by
the address it was called at: called at `https://uag1-adm.example.test:9443`, it presents itself as
`https://uag1-adm.example.test:9443/admin`; called at `https://192.0.2.37:9443`, it presents itself
as `https://192.0.2.37:9443/admin`. An identity provider which was told the name refuses the
address (Omnissa Access answers `An error occurred while launching the application`). So for a row
whose INI turns admin SAML on and whose `Fqdn` is a name, the script signs in at the `Fqdn` and
runs the seven checks there. Three things keep this safe:

1. The wait for the admin service still uses the management address of the INI. Nothing answered
   at this address before the deployment, so what answers now is the new VM.
2. After the sign-in the script reads the settings of the appliance behind the name and compares
   its management address (`ip1` with two or three NICs, `ip0` with one) with the INI. The console
   says `<fqdn> is the new appliance: it reports ip1=<address>, the management address of the INI`.
3. When the name leads to another appliance, the row fails before any check: `<fqdn> leads to
   another appliance: it reports ip1=<x>, and the INI deployed ip1=<y>. Nothing was checked on
   it.` The name record or the `Fqdn` of the row is corrected, then `-Resume` verifies again.

The dry run says so for each such row (`admin SAML on: the browser login and the verification use
the Fqdn of the row ...`), and the column `VerifyAt` of its validation table shows the name. A row
whose `Fqdn` is an address, and a row whose INI leaves admin SAML off, are reached at the address
of the INI as before. Before 0.10.6 `-Mode Deploy` opened this sign-in at the address, and a
deployment with Omnissa Access as the identity provider failed at its verification although the
appliance was fine; a run folder of such a run is finished with `-Resume` on 0.10.6.
The console rings its bell when this sign-in opens. Left unanswered for 5 minutes, it is asked for
again, and the run waits 10 minutes for the answer before the row fails (`-SignInAnswerMinutes`,
section 7.5).

**A run nobody watches, and admin SAML.** With no console (a scheduler) such a sign-in cannot
open: the VM is deployed, and its row stops at the verification. With `-NoGuide` on a console the
sign-in opens, and a sign-in nobody finishes stops the row there, since it is not offered again.
Since 0.11.6 the dry run says so for each such row. With no console: `admin SAML on, and this
session has no console: the appliance is deployed, then its verification needs a browser sign-in
at a console, so the row stops there. A -Resume of the run on a console signs in and finishes it;
nothing is deployed again`. With `-NoGuide` the middle reads `its verification opens a browser
sign-in here, and a sign-in nobody finishes stops the row there (with -NoGuide it is not offered
again)`. Nothing is refused: an unattended deployment followed by `-Resume <run folder> -Apply` on
a console is a way of working.

**Into service (since 0.11.2).** First, what the words mean. A load balancer asks every appliance
the same small question, over and over: "are you ready?" (it fetches the health URL,
`https://<Internet address>/favicon.ico`). An appliance in service answers 200, and the load
balancer sends it users. A quiesced appliance answers 503, and the load balancer sends it nobody.
An INI with `quiesceMode=true` makes the new appliance start quiesced, on purpose: it can be
looked at before any user reaches it.

So a deployment from such an INI ends with an appliance which is fine and which nobody can use
yet. `[verified]` means "this appliance is what the INI asked for". It does not mean "users are
on it". Somebody has to let it in. Since 0.11.2 the script does:

```powershell
./UAG-Automated-Deploy.ps1 -Mode Deploy -Workbook ./uags.xlsx -IniFolder ./ini `
    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 -PackageRelease 26.09 `
    -VCenterCredential $vc -SkipCertificateCheck -IntoService -Apply
```

With `-IntoService`, each row goes on after its seven checks pass:

1. `into service: un-quiesce <vm> and require 200 on https://<ip0>/favicon.ico within 300 s`.
2. `quiesceMode set to false`, then the wait for the appliance to say it is running (on 2609 this
   can take a few minutes; `-CutoverWaitSeconds` is the limit, 300 by default). The wait prints
   its own lines while it runs (`Waiting for the appliance to settle (RUNNING, up to 300s)...`,
   a line per poll, `Settled after <n>s: status RUNNING, quiesce disabled.`), and `overall status
   RUNNING` closes it.
3. The health URL has to answer 200.
4. The seven checks run once more, with the appliance expected in service: check 5 reads
   `quiesceMode=false as intended`, check 6 `answered 200 (in service)`.
5. `[in service] <vm>`.

Three ways to decide, and what each does:

| Given | What happens after the verification |
|---|---|
| `-IntoService` | Each new appliance is put into service, as above. |
| `-StayQuiesced` | Each appliance which boots quiesced stays quiesced. Nothing is asked. A row whose INI sets no `quiesceMode=true` is in service from its first boot, with the switch or without it; since 0.11.6 the plan names such rows (`In service from the first boot (...): <rows>.`). |
| Neither, on a console, with `-Apply` | One question before the plan, when a row boots quiesced: `Put each new appliance into service once it is verified? (yes/no)`. Only the whole word `yes` or `no` is taken. |
| Neither, with no console, with `-NoGuide`, or in a dry run | Nothing is asked. Each stays quiesced, and the plan says so. Since 0.11.6 a `-CutoverWaitSeconds` given to a run in which the question will not be asked is named as unused in the plan (`[ignored] -CutoverWaitSeconds: without -IntoService no appliance is put into service in this run ...`). A dry run on a console with a row booting quiesced prints no such line: its apply asks. |

The answer is kept with the run, so a later `-Resume` goes to the same end and asks nothing.

**Forgot it, or said no? The run says how to finish.** A run which ends with appliances verified
and still quiesced closes with their names and one command, ready to copy:

```text
  Rows: 4 of 4 verified (done), 4 of them still quiesced (out of service).
  ...
  Next: 4 appliance(s) verified and still quiesced, so out of service: <vm>, <vm>, <vm>, <vm>.
        To put them into service (un-quiesce, 200 on the health URL, the seven checks once more):
    ./UAG-Automated-Deploy.ps1 -Resume '<run folder>' -IntoService -Apply
```

This command deploys nothing and verifies nothing a second time first. It asks for the vCenter
credential (check 1 looks at the VM), for the admin password only when an appliance still has
its local admin on, and it opens one browser sign-in per appliance with admin SAML on. It asks
for no root and no UEM password. It works for a run folder made by an earlier version too. Run
it before a VM of the run is renamed or powered off in vCenter: check 1 looks for the VM under
the name the run deployed, and expects it powered on. Leave the `NewName` cell and the `name=` of
the INI as they were, too: since 0.11.6 a resume refuses a row whose VM name changed since the run
launched its child (`the VM name of the replacement of this row changed since the run launched it:
...`, section 13.1).

**Stepped away during the sign-ins?** Nothing is lost. Each row whose sign-in nobody finished
reads `failed at verify`, and `What failed` says `Next: nothing is to be fixed: resume (the
command below) and finish the browser sign-in when it opens`. The command below it is the plain
resume of the run. Because the decision is kept with the run, this one command verifies each row
and then puts it into service.

A verification which fails stops its row before the un-quiesce: an appliance which failed a
check is never put into service. When the way into service itself fails (`[FAILED] into service,
<vm>: ...`), the row reads `failed at service`, and a resume goes on at this step. An appliance
un-quiesced before the failure stays un-quiesced: the script does not quiesce it again.

On disk: `deploy/<Name>/<vm>.transcript.txt` (the child's output, scrubbed), `<vm>.ovftool-log.txt`
(copied and scrubbed), `<vm>.prepared.ini` when the script filled a key (the INI the child read; the
console names it right after the run folder is made: `Prepared INI of <Name>: <path>`), the state
`deployed` then `verified` or `failed`, `verify/<Name>/` as in step 2. With `-IntoService`:
`verify/<Name>/service/` with `into-service.txt` (the lines of the un-quiesce and of the health
URL) and the files of the seven checks run in service, and a step `service` in the results.
The launch copy of the INI (`deploy/<Name>/<vm>.launch.ini`, with the vCenter password inside
`target=`) exists only while its child runs, in a folder restricted to the current user (or, when the
run folder cannot be restricted, in a private `uag-launchcopy-*` folder under the temporary folder),
and is deleted after the child. After an interrupted run, `-Resume` of the run deletes a copy whose
child has ended (section 15.1). `<name>.cfg`, which the module leaves behind with the settings JSON,
is deleted too.

Stops on its own when:

- the dry run finds a refusal: nothing starts;
- a same-named VM exists in the VM folder the new VM goes to (without `-AllowOverwrite`; since
  0.11.7 a VM of the name in another folder does not count), or an address answers (without
  `-AllowAddressInUse`);
- a VM folder the INI or a column names is not in vCenter (since 0.11.6);
- right before its launch, the name of a row let through on the per-folder ground is found taken
  in its folder, or the folder is gone (since 0.11.7): the step `guard` reads failed, nothing is
  launched for the row;
- after a child, a VM of its name kept in another folder is gone, changed or unreadable (since
  0.11.7): no later row is launched (`[not launched] <vm>: a VM kept outside the folder of an
  earlier new VM is gone, changed or not readable; -Resume launches it`), and the exit code is 1;
- on a resume, the child an earlier process started for the row may still run (since 0.11.7):
  nothing is launched for the row in this process (`[not launched] <vm>: the child an earlier
  process started for this row still runs (pid <n>), ...`), and the next resume launches it once
  the child has ended;
- there is no console and a child would ask for something (section 3.6);
- a child fails: its row is `failed`, the next appliance still runs;
- the new appliance's admin API does not answer within `-BootTimeoutMinutes`: the row is `failed`,
  and `-Resume` verifies it again later;
- with `-IntoService`, the health URL does not answer 200 within `-CutoverWaitSeconds`: the row is
  `failed` at `service`, and `-Resume` goes on at this step.

### Step 4. Import a saved configuration

Dry run with the connection test:

```powershell
./UAG-Automated-Deploy.ps1 -Mode Import -Workbook ./uags.xlsx `
    -FromRun ~/UAG-Automation/runs/<stamp>-export -TestConnection
```

`-TestConnection` signs in to each appliance and compares its identity with the file, without sending
anything.

What to expect: per appliance `[reachable, same appliance]` or `[reachable, IDENTITY DIFFERS]` with the
differing fields, the admin SAML change when the file would turn it on, turn it off or point it
elsewhere, the side objects found (auth-method files, ssh keys), then
`DRY RUN: nothing was sent to any appliance.`

An import restarts the edge services of the appliance, so sessions through it can drop. Run it in a
maintenance window, one member of a load-balanced pair at a time.

Apply:

```powershell
./UAG-Automated-Deploy.ps1 -Mode Import -Workbook ./uags.xlsx `
    -FromRun ~/UAG-Automation/runs/<stamp>-export -Apply
```

What to expect: `About to OVERWRITE the live configuration of <n> appliance(s):` with one line per
appliance (its name and its `Fqdn`), the phrase `IMPORT <n>`, then per appliance, one at a time,
under a heading such as `[1/2] UAG1  import  -> uag1-adm.example.test:9443`:
`backup saved: <n> file(s) under import/<Name>/backup`
(the full export of step 1, the rollback; when the import of the row runs a second time in one run
folder, its backup goes to a folder `retry-<time>/` inside it and the first backup stays the rollback;
a backup which could not read a part the import would overwrite stops the row with nothing sent, its
files go to `incomplete-<time>/`, and the next attempt makes the backup again), the identity match, the admin SAML guard, the auth-method
objects first, `PUT accepted (HTTP 200)` with the appliance's warnings (`UAGW00384` is expected: the
OVF network block cannot be changed by an import), the settle poll until every enabled edge service
reports RUNNING, `read-back equals the file` or the count of differences, the ssh keys through
`/rest/v1/config/system`. The run stops at the first failed appliance unless `-ContinueOnError`.
An appliance keeps a setting the file does not hold. Since 0.11.22 the read-back of `Import` tells
two cases apart: a setting the appliance held before the import, which the file lacks, is listed as
kept from before the import and counts as a difference (the appliance is not what the file says); a
setting the appliance itself added with its default is a note, as before. In a cycle the target is a
new appliance, so both are notes.
An accepted PUT is recorded in the state file at once: a `-Resume` after an interruption goes on at
the settle poll and the read-back (`[resume] the PUT of this import was accepted earlier in this run
...`), with no new backup and no second PUT.

Three more cases, in plain words:

- **An appliance with no export file in the source** is not touched. The run lists it under
  `SKIPPED, no export file for <n> appliance(s) (unchanged):`, and its line in the results reads
  `noJson`. A resume of the run reports such a row the same way again, as 0.11.5 did, and since
  0.11.6 `-Only` of the resume may name it, as long as the run selected it. A row added to the
  workbook since, which does have a file in the source, is left out of the resume with one note:
  start a new run for it.
- **An import stopped during its PUT** (Ctrl+C, a closed window) is reported as in progress, with
  the folder of its backup named (since 0.11.22): the appliance may hold the file, a part of it, or
  neither. Look at the appliance in its Admin UI before the resume. When the row's detail says the
  appliance accepted the PUT, the resume does not send it again; otherwise it imports again from the
  start, over anything changed by hand in between.
- **A PUT with no answer the script could read** (a time limit, a lost or refused connection)
  fails the row at `import`, and its detail ends `The PUT got no answer the script could read (a
  time limit, a lost or refused connection): the appliance may hold the file, or not.` (since
  0.11.6). Nothing was recorded as accepted, so a resume runs the import of the row again from its
  start, a new backup included. Before the resume, look at the appliance in its Admin UI. The first
  backup is safe: the one of the resume goes to a folder of its own inside it (`retry-<time>/`), and
  a rollback reads the first, the appliance as it was before any import of the run.

On disk: `import/<Name>/backup/`, `<Name>.put-response.json`, `<Name>.readback.json`,
`<Name>.diff.txt`, the `system-*` and `authmethod-*` put and read-back files.

A rollback is the same command with `-FromRun <the import run> -Only <Name> -Apply`: the pre-change
backup under `import/<Name>/backup/` is the source. The backup is always the complete export: an
Export switch on the command line of an import (`-NoIni`, `-NoCertificates`, `-NoSamlMetadata`,
`-SamlSpHostName`) prints `[ignored] <switch>: an Export switch.` and changes nothing in it: every
part of the export, nothing added. Up to 0.11.5 these switches shaped the backup all the same.

### Step 5. The cycle

The cycle chains the steps for each row: the old appliance at `Fqdn` is replaced by the one its
`IniFile` describes.

**What has run and what has not.** The cycle in place (`-InPlace`, at the end of this step) has
replaced appliances on the authors' test systems, several times. The cycle side by side, the
default shown first here, is not yet proven in the lab, its cut-over by quiesce included
(`NOT-YET-PROVEN.md`): its first run belongs on a pair nobody depends on.

Dry run first:

```powershell
./UAG-Automated-Deploy.ps1 -Mode Cycle -Workbook ./uags.xlsx -Only UAG1,UAG2 `
    -IniFolder ./ini -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `
    -PackageRelease 26.09 -VCenterCredential $vc -ImportAfterDeploy -RetireOld
```

What to expect from the dry run:

1. Every check of the Deploy dry run, in the same sections.
2. Under `Plan`, the table `Cycle plan`, with one line per replacement. `Block` is the block's rank,
   `Seq` the row's place inside its block, and `Pos` its place in the whole run, the `[pos/total]`
   every heading of the row starts with. The other columns: the name, the `Pair` and `Order` cells,
   the old appliance, its authentication mode, the new VM, the address where it will be verified
   and whether it boots quiesced.
3. `Blocks:`, a table with one line per block: its `Pair` value (`-` for a row without one), its
   rows, and how many appliances are out of service together. Side by side this column reads `none`,
   and one sentence under the table says why: `Side by side: every row of a block is replaced in its
   block; the old appliances keep serving until each row's cut-over.`
4. With rows using `AuthMode SAML`, one line on when the browser sign-ins are asked for (below).
5. `Children:` names where the `uagdeploy.ps1` children run, and why. On this command line:
   `Children: one after the other in this console. Why: -ThrottleLimit not given (the default keeps
   a cycle in this console). Every other step runs in this console.` On macOS and Linux the reason
   goes on with `; separate windows need Windows` (section 9.6). The warnings and notes of section
   9.6 follow. A resume in which every row is deployed already has no `Children:` line: no child
   is left to run.
6. Under `What happens`, the order of work as a numbered list (shown below).
7. The gate rule: `Next block only when every row of the block is done; a row stopped for review
   or needing action stops the run; a failed row stops it unless -ContinueOnError.`
8. `Never in this run:`, what the run will not do, as a list. Here: `the old VM powered off or
   deleted` and `the old appliance quiesced before the new one answers 200`.

The steps of this dry run:

```text
  Steps per block:
    1. export                old, each row
    2. uagdeploy child       in this console; the old appliances keep serving
                             until each row's cut-over
  Then per row in this console, in Seq:
    3. verify
    4. import                the export into the new appliance
    5. second verification
    6. cut-over by quiesce   new 200, then old 503, 300 s each
    7. retirement checklist
```

**The sign-ins of a cycle, and who must be at the console.** A row with `AuthMode SAML` needs a
person: a browser opens, and the administrator signs in at the identity provider.

- Since 0.10.3 a cycle asks for these sign-ins **block by block**, right before the exports of
  each block. Earlier versions asked for all of them before the first block; by the time a later
  block started, its sessions had expired and the browser opened a second time.
- **By default every sign-in asks for the password and the second factor.** Each sign-in opens a
  browser of its own and closes it when the sign-in is done (section 7.5). So the keyboard is
  needed at every sign-in: at the start of each block, and once more for each new appliance
  whose INI turns admin SAML on.
- With **`-SharedBrowserProfile`** all the sign-ins of a run share one browser window, which
  stays open until the run ends. The first sign-in asks for the password and the second factor.
  The later ones open as tabs of the same window and close by themselves, for as long as the
  identity provider still knows the browser. The keyboard is then needed for certain once, at
  the first sign-in of block 1. Whether a later sign-in asks again is the identity provider's
  decision: after a long block its session may have ended. Section 7.5 says when this switch is
  the right choice, and section 15.9 when it is not.
- The console **rings its bell** right before each sign-in opens (`-NoBell` turns it off), so an
  administrator looking elsewhere hears it. With one browser for the run the bell also rings
  before a sign-in which then passes by itself; a glance at the browser tells which kind it is.
- So somebody is near the console **at the start of every block** holding such a row. A block takes
  about 15 to 25 minutes; the plan names the blocks in one line under the `Blocks:` table, for
  example `SAML rows: the browser sign-ins of a block are asked for at its start, right before its
  exports, so somebody must be at the console at the start of every block.`
- A replacement whose INI turns admin SAML on needs one more sign-in, on the new appliance, when
  its verification starts: after the upload and the first boot, 10 to 15 minutes into the block.
  The sign-in opens at the `Fqdn` of the row, the name the identity provider knows the appliance
  by (in a cycle in place since 0.8.2, in `-Mode Deploy` since 0.10.6; section 7.5).
- **A sign-in nobody finished within 5 minutes is asked for again.** The console rings and says
  `[waiting] the browser login for <host> was not finished in time. Type yes to open it again, or
  no, then press Enter. With no key within 10 minute(s) the sign-in is not opened again and its
  failure stands (-SignInAnswerMinutes; 0 waits with no limit). ...`. The question itself stands
  right below it, `Open the browser login for <host> again? (yes/no)` (since 0.10.6; before, it
  showed only once a key was pressed, and it still does in a window too narrow for its line). The
  bell rings once a minute until a key is pressed. `yes`, the whole word, opens the sign-in again. `no` lets the row fail, as every
  version before 0.10.4 did after the 5 minutes; so does `-NoGuide`, without a question.
- **When nobody comes, the question gives up after 10 minutes** (since 0.10.5). The console says
  `[note] no answer within 10 minute(s): the browser login for <host> is not opened again, and
  the failure of the sign-in stands (-SignInAnswerMinutes 0 waits with no limit)`, and the row
  fails as after a `no`. With nobody at the console a row therefore fails 15 minutes after its
  sign-in opened: 5 minutes of the sign-in, 10 of the question. The run then stops after the
  block, as after any row not done, and `-Resume` continues the row at the step of the
  sign-in, with nothing uploaded twice. `-SignInAnswerMinutes <n>` sets
  another time, up to 1440 minutes (one day); `-SignInAnswerMinutes 0` waits with no limit, as
  0.10.4 did. Once a key is pressed the time limit is over: the console then waits for the
  answer and the Enter key.
- **One time limit no switch changes: the sign-in page itself.** The identity provider and the
  appliance each give a login page a time of their own. A page left open for long has run out
  when the administrator comes back, whatever `-SignInAnswerMinutes` says. This does no harm:
  `yes` at the question opens a fresh sign-in.
- The other appliances of the block are not left alone while the question waits: a deployment
  still running in its own window is judged when it ends, and after a failure its old appliance
  is started again. When the sign-in is the one on a new appliance of an in-place run, the old
  appliance of the row is already off: the row is out of service until the sign-in is done, and
  after a failure until the `-Resume`.
- With no console at all (a scheduler), a cycle with such a row stops before its first block, and
  nothing is exported or shut down.
- **A row signed in to with the local admin whose INI turns admin SAML on** (`AuthMode` JWT or
  Basic for the old appliance, `[adminSAMLSettings] enable=true` for the new one) is not refused:
  its old appliance needs no browser, only its replacement does. Since 0.11.6 the dry run warns
  about each such row (`the replacement's INI turns admin SAML on, so the run signs in to it
  through a browser at its verification, after its deployment ...`), and the administrator
  chooses: be at the console then, or let the row stop there and finish it with `-Resume` at a
  console. The line names the step of the sign-in from where the row stands: in a fresh run the
  verification after the deployment, on a resume the step the row continues at (its verification,
  its import, its second verification, its cut-over or its way into service). Side by side the
  old appliance serves meanwhile. In place its old VM is off by then: the addresses are out of
  service until the sign-in, or served, unverified, by a replacement which boots in service. A
  row stopped at such a sign-in stops the run at the end of its block unless `-ContinueOnError`.
  In place, a row stopped at its first verification reads `action needed` (the replacement runs,
  the old VM is off, and the script leaves both as they are), which stops the run at the end of
  its block even with `-ContinueOnError`. With no console the apply says it once more before the
  first block (`[warn] with no console the replacement of <Name> stops after its deployment, at
  its verification: ... The run is not refused: ...`). This line names the rows of the first
  block holding such a row; the rows of later blocks follow in one closing sentence, `The same
  sign-in waits for <Name> in a later block, which the run does not reach while a row before it
  stops the run`, since a stopped row ends the run at the end of its block. A row with `AuthMode
  SAML` gets the same warning on a resume once no sign-in on its old appliance is ahead (in
  place: a row past its export, whose old VM is off).
- **An import which turns admin SAML on** (`-ImportAfterDeploy -AllowAdminSamlChange`, an old
  appliance with admin SAML on, an INI which leaves it off). After such an import the local admin
  of the new appliance is off, so the second verification and every step after it sign in through
  a browser. The plan cannot know this: the export is made by the run. Since 0.11.6 a cycle with
  no console says so right after the export of the row (`[warn] the export of <Name> has admin
  SAML on and the INI of its replacement '<vm>' leaves it off: ...`), and the row stops at its
  second verification until a `-Resume` at a console signs in. Nothing is refused.

**The UAG local admin, and when it is asked for.** The local admin credential serves the rows with
`AuthMode JWT` or `Basic`, and only for work on the OLD appliance: its export, and the quiesce
steps on it. Since 0.10.3 a cycle asks for it only when such a row still has such a step ahead. A
cycle whose rows all use `AuthMode SAML` asks for none. `-Credential` or `-SecretName` is taken as
given. The passwords of the NEW appliances (root and admin) are asked for as in `Deploy`; they are
other passwords, by design.

Apply with `-SkipCertificateCheck -Apply` added. Under `Confirmation` the run names what it is
about to do, then asks for the phrase:

```text
  About to REPLACE 2 appliances in 1 block (the largest holds 2 rows):

    uag1-adm.example.test  ->  UAG1-2609
    uag2-adm.example.test  ->  UAG2-2609

  This run:
    - CREATES virtual machines
    - IMPORTS the saved configuration into the new ones
    - MOVES TRAFFIC by quiesce
  Type 'CYCLE 2' to continue (anything else cancels):
```

After the phrase and the credentials the run goes block by block. Each block is a section of its
own, `Block 1 of <m> (pair A): UAG1, UAG2`, with `Children: one after the other in this console`
under the title (left out on a resume when every row of the block is deployed already), then the sign-ins of the block when it has SAML rows (`Sign-ins of block 1  (2 SAML
rows, right before the exports of the block)`), the exports of every row of the block, each row's
deploy and chain, and last `Block 1 done: 2 in service, 0 failed, 0 for review, 0 needing action, 0
not attempted (<n> min)`. Each step of a row has a heading starting with `[pos/total] <Name>`, for
example `[1/2] UAG1  export  (block 1, 1 of 2)`. Per row:

1. `export of the appliance being replaced (<fqdn>:9443)`, the export lines of step 1, then
   `release of the appliance being replaced: <version>; the OVA of its replacement: <release>`. An
   INI holding an address of the old appliance, on whatever interface of the two, is refused here:
   both appliances stay up for the cut-over (the side-by-side option; `-InPlace` expects the same
   addresses, below).
2. The deploy and the seven checks of step 3. A `quiesceMode=true` INI boots the replacement quiesced,
   out of the pool; check 6 then expects 503 from the health URL. Since 0.11.6 the dry run of a
   cycle says so in a note, `[note] line <n>: quiesceMode=true: the 26.09 package honors it and
   the appliance boots quiesced; the cut-over un-quiesces it after its checks`. Up to
   0.11.5 the line was a warning advising a step the cycle takes itself; side by side with
   `-ManualCutover` it stays a warning, since the operator un-quiesces the appliance. An INI
   without `quiesceMode=true` boots the replacement in service: a pool which holds its address
   already sends it traffic from its first boot, before its checks and its import. Since 0.11.6
   the dry run warns about each such row (`the replacement boots in service ...`, section 13.3);
   a workbook column `[General] quiesceMode` with `true` in the cell of the row keeps it out of
   service until the cut-over.
3. With `-ImportAfterDeploy`: `import of the export into the new appliance (<address>): uagName
   <new name>, quiesceMode true kept until the cut-over, the network block the new appliance's own;
   allowedHostHeaderValues extended to ...`, then the import lines of step 4.
4. `second verification: the enabled services of the live configuration RUNNING (...); release <x>
   from the OVA; quiesceMode true as intended`, the checks, `[verified] <vm> with its imported
   configuration`. Check 7 reads `[not run]` here, with its reason: this is expected (section 8).
5. `cut-over: un-quiesce <vm> and require 200 on https://<ip0>/favicon.ico, then quiesce <old> and
   require 503 on https://<old ip0>/favicon.ico`, then `new appliance: quiesceMode set to false`, the
   settle poll (`Waiting for the appliance to settle (RUNNING, up to 300s)...`, one line per 10 s),
   `new appliance: overall status RUNNING`, `new appliance: ... answered 200 after <n> s (in
   service)`, then the same for the old appliance with QUIESCE and 503, and `[done] <Name>: traffic
   moved: the new appliance answers 200, the old one 503`. With `-RetireOld`, the retirement checklist
   follows: leave the old appliance quiesced for the soak period, move DNS and pool entries, keep the
   export as the rollback, power off and delete by hand later, remove it from monitoring and consoles.
   Since 0.10.4 its last line, number 7, says security workarounds are not carried over: one applied
   from the console of the old appliance is not in the new one (section 12).

**The health URL of each appliance (since 0.11.6).** The URLs of the cut-over are the ones each
appliance holds, as the load balancer probes them: the `healthCheckUrl` of the new appliance, read
right before the cut-over through the session the row already has, and the one of the old
appliance, read from its export of this run (so nothing more is sent to it). Each appliance is
judged on its own address: a setting holding a path is probed on the `ip0` of the appliance it
belongs to, and no setting means `/favicon.ico` there. Of a setting which is a full URL (a
virtual address of the load balancer, for example) only the path and the query are probed, on the
`ip0` of the appliance, with one note: `[note] healthCheckUrl read from the new appliance
('<setting>', probed as <url>) is a full URL: a cycle judges each appliance on its own address, so
only the path and query of the setting are probed, on the ip0 of the appliance; the host the
setting names is not probed`. Probed as written, such a URL was one URL for both appliances after
an import, and the old appliance could be quiesced on a 200 the new one never gave. How an
appliance itself takes a full URL in this setting is not known yet: no appliance of the authors'
lab holds one. Should the two URLs still be one (the INI of a side-by-side replacement on the
`ip0` of the old appliance, say), the cut-over stops before anything is changed: `cut-over
stopped: both appliances would be judged on one URL (<url>); nothing was changed`. A user name or
a password inside a health URL shows as `https://***@host/...` in every line and record; the
request itself goes to the URL as the appliance holds it. A setting which cannot be read is
probed as `/favicon.ico`, after one note: `[note]
healthCheckUrl not read from the new appliance (<reason>); /favicon.ico, the default, is probed in
place of what could not be read`. The read never opens a sign-in of its own. When the appliance
refuses the session, the reason says `HTTP 401, the session was refused; this read does not sign
in again`, and the one sign-in of the step comes where it came before, at the read of the quiesce
state.

A load balancer asks one URL of every member of its pool, so the two appliances should hold the
same setting. When they name different paths, a warning says so before the un-quiesce, and the
step goes on: `[warn] healthCheckUrl differs: the new appliance holds '<new>', the old appliance
'<old>' (its export of this run). ... give both the same setting, or check the monitor of the
pool`. The note and the warning are kept in `verify/<Name>/cutover.txt` and `run.log`, the warning
in `errors.log` too. The in-place finish reads and compares the same way, and the drain below
takes the URL of the old appliance from its export. Up to 0.11.5 a cycle probed `/favicon.ico`
whatever the setting said.

**A failure at the old appliance, after the new one serves (since 0.11.6).** Once the new
appliance answers 200 it is in service, whatever happens next. A failure at the old appliance then
says so, and never opens a second browser sign-in: `old appliance: quiesceMode not read (GET
/rest/v1/config/system); not quiesced, so both appliances serve` when its quiesce state cannot be
read, or `old appliance: the cut-over stopped here (<why>)` for any other failure. The detail of
the step starts `the new appliance is in service (200 on <url>)`, says what became of the old
appliance, and ends `A -Resume of the run reads both quiesce states and finishes the cut-over`.
Until then both appliances may take traffic, side by side in the pool. When the detail says to
check the quiesce state of the old appliance in its Admin UI, do so before the resume.

The same holds when the sign-in to the old appliance fails (nobody at the browser, a wrong local
admin password). Since 0.11.22 such a row reads `failed at cutover`, never done: `the new appliance
is in service (200 on <url>); the sign-in to the old appliance failed (<why>), so it was not
quiesced and both appliances serve (200 on <url>). A -Resume of the run signs in again and finishes
the cut-over; it needs no sign-in once the old appliance is quiesced in its Admin UI or powered off`.
Before, the row read done with the old appliance still taking traffic. With no session the health URL
of the old appliance decides: 503, it is out of the pool already and the cut-over is done; no answer
in three reads, it is taken as powered off, the row is done and one warning says to check in vCenter;
any other answer leaves the row `failed at cutover`. An appliance which refused the sign-in itself, or
answers with a redirect or a certificate this computer does not trust, runs: it is never taken as
powered off.

A failed row leaves the rest of its block running; the next block starts only when every row of the
block is done. A row stopped for review (an import with differences) or needing action stops the run
after its block; a failed row stops it too unless `-ContinueOnError`. Every row of a later block is then
left `notAttempted` and `-Resume` picks the run up there (section 9.6). `-ManualCutover` records the
hand-over and touches neither quiesce state. The script never deletes a VM, powers one off only
with `-InPlace`, and renames one only with `-RenameOld`.

At the end of the run, when at least one row is `done`, a yellow notice addresses the vCenter
administrators: the replaced UAG VMs should be removed from the hosts' automatic startup list and the
new ones added (vSphere Client: host > Configure > VM Startup/Shutdown; PowerCLI `Get-VMStartPolicy`,
`Set-VMStartPolicy`), with a table of OLD VM and NEW VM per done row. The script cannot read or change
this setting (the vSphere REST API has no operation for it), so the table names the VMs only. The
notice is kept as `vcenter-startup-notice.txt` in the run folder; the retirement checklist repeats it.

**The in-place variant** (`-InPlace`, section 9.2): the replacement takes the addresses of the
appliance it replaces, so the pool and DNS never change. The row's `VmName` names the old VM in
vCenter when it differs from `Name`; the INI's `name=` must differ from the old VM's name, unless
`-RenameOld` renames the old VM first (section 9.8) or the new VM goes to another VM folder than the
old one (section 6.7, not yet proven in the lab).

**Before the first in-place run, read section 9.6.** In place, the rows of one block can be out of
service at the same time. Two appliances behind the same load balancer therefore carry different
`Pair` values, or the service behind them stops for the length of the deploy.

Dry run first:

```powershell
./UAG-Automated-Deploy.ps1 -Mode Cycle -Workbook ./uags.xlsx -Only UAG3,UAG4 `
    -IniFolder ./ini -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `
    -PackageRelease 26.09 -VCenterCredential $vc -InPlace -ImportAfterDeploy `
    -RetireOld
```

What to expect from the dry run, section by section (the samples show two rows of one block; the
names are examples):

1. `vCenter`: a table with, per row, the new VM and whether its name is free, the old VM found in
   vCenter with its id, and its power state (the first sample of section 5 shows it).
2. `Address probes`: one line per address of each INI with what answers on it. An address in use
   is a warning here, not an error, and the warning is said once under the table: `[warn] an
   address in use is expected with -InPlace: the appliance being replaced holds it until its
   shutdown, after which the addresses are probed again`.
3. `Plan`: the `Cycle plan` table, then `In place:` and `Blocks:` (first sample below). `Out of
   service together` and `About` say how many appliances are down at the same time while the block
   runs, and for about how long. Read these two columns before typing the phrase.
4. A note on what follows a guest shutdown refused or not done in time: on a console, a question
   before any hard power-off (section 9.9).
5. `What happens`: the steps as a numbered list (second sample below), then the gate line.
6. `Never in this run:`, what the run will not do: `a VM deleted`; `an appliance shut down before
   its export completed or before the console is free for its replacement`; `the old VM powered on
   again while its replacement is powered on or while its child may still run`.

The in-place and blocks tables of the plan:

```text
  In place:

  Name  Old VM  New VM   Addresses
  ----  ------  -------  -------------------------
  UAG5  UAG5    UAG5NEW  192.0.2.50, 198.51.100.50
  UAG6  UAG6    UAG6NEW  192.0.2.60, 198.51.100.60

  Each old VM is shut down after its export, when the console is free; its new
  VM is deployed on its addresses.

  Blocks:

  Block  Pair  Rows        Out of service together  About
  -----  ----  ----------  -----------------------  -----------
  1      A     UAG5, UAG6  one at a time            16 min each
```

The steps:

```text
  Steps per block:
    1. export                old, each row
    2. shutdown              old, through vCenter, only when the console is
                             free for its replacement
    3. uagdeploy child       in this console
  Then per row in this console, in Seq:
    4. verify
    5. import                the export into the new appliance
    6. second verification
    7. into service          un-quiesce new, 200 within 300 s
    8. retirement checklist
```

The variants, one sentence each:

- With `-RenameOld` the in-place table gains the column `Renamed to`, the steps gain `rename  the
  old VM to <its name>-old, through vCenter` between the export and the shutdown, and `Never in
  this run:` adds `a child launched while a VM the pre-flight did not name holds the name of its
  replacement` (section 9.8).
- When the pre-flight names a VM which OVF Tool replaces (`-AllowOverwrite`, or a resume after a
  failed child), `Never in this run:` names this VM as the one exception to "a VM deleted"
  (section 9.2), and adds `(a VM of the name in another VM folder is left alone: read from the
  stock script and the OVF Tool options, not yet proven in the lab)`. A run with a row let through
  on the per-folder ground adds `a further launch or shutdown once a VM of the name kept outside
  the folder of a new VM is found gone, changed or not readable after a child` (since 0.11.7).
- On Windows with `-ThrottleLimit 2 -AllowChildPrompts` the sentence under the in-place table reads
  `when a window slot is free`, step 3 reads `uagdeploy child  in its own window`, and the blocks
  table reads `2 of 2` under `Out of service together` and `22 min` under `About` (section 9.6).
- A row without a `Pair` value is a block of its own: `-` under `Pair`, `1 of 2` and `16 min`.

Apply with `-SkipCertificateCheck -Apply` added (the confirmation lists `SHUTS DOWN the appliances
being replaced after their export` and `puts the new ones INTO SERVICE on the old addresses` among
what the run does). Per row, after the phrase, each step under its own heading: the export as
above; under `[1/2] UAG5  shutdown  'UAG5' through vCenter`: `shutdown of the appliance being
replaced: VM '<old>' through vCenter`, `<old>: guest shutdown requested (VMware Tools); waiting up
to 180 s`, `<old>: powered off after <n> s` (when the guest does not answer in time, the question
of section 9.9: `'<old>' is still powered on after 180 s. Force a hard power-off? (yes/no)`), `the
addresses of the replacement are free (...)`, `no VM named '<new>' in vCenter <host>: the name is
free for the replacement` (the guard before the launch, section 9.2); the deploy and the seven
checks on the old addresses; the import and the
second verification as above; then `into service: un-quiesce <new> and require 200 on
https://<ip0>/favicon.ico (in place: the old VM '<old>' stays powered off)` (the URL is the
`healthCheckUrl` the new appliance holds since 0.11.6, `/favicon.ico` by default), `new appliance:
quiesceMode set to false`, the settle poll, `answered 200 after <n> s (in service)` and `[done]
<Name>: in service: <new> answers 200 on ...; the old VM '<old>' stays powered off as the rollback`.
With `-RetireOld`, the in-place checklist: the old VM is the rollback (power the new VM off, then the
old one on), keep the export, delete the old VM by hand after the soak period. Since 0.10.4 its last
line, number 6, is the same line on security workarounds (section 12).

When the deploy fails before the replacement is powered on, the console reads `[restored] '<old>'
powered on again (the replacement is absent); -Resume shuts it down again and deploys`, and the old
appliance serves again within a few minutes. A child which failed in a window of its own says why
under its `[FAILED]` line: `Its transcript says:`, then the lines of its transcript naming an error
(Step 6 has an example). When the replacement is powered on but failed its
verification, both VMs exist and the console prints `[action needed]` with the two by-hand steps.
Section 9.2 has the other cases.

Stops on its own when:

- the dry run finds a refusal of the Deploy dry run (Step 3), or one of a cycle: since 0.11.6 a new
  VM named like the VM it replaces (side by side) or like the old VM of another enabled row (side by
  side and in place), with or without `-AllowOverwrite` (section 6, choice 2), or, in place, a VM
  under the new name which is not powered off and is not the old VM of the row;
- a resume finds the VM name of a row changed since its run launched the child of the row
  (since 0.11.6; Step 6);
- any step of a row fails: the row is `failed` at its step, the old appliance stays in service, and
  the rest of its block goes on;
- the new appliance does not answer 200 within the window: the old appliance stays active, and the
  record says so;
- both appliances would be judged on one health URL: the cut-over changes nothing (since 0.11.6);
- in place, the dry run finds a network key the placement discovery could not fill (section 11.1);
- in place, the dry run finds a VM folder the INI or a column names missing in vCenter: nothing is
  exported or shut down (since 0.11.6; OVF Tool would have stopped after the shutdown);
- in place, a hard power-off is declined (section 9.9);
- in place, the old VM does not power off, or an address still answers after the power-off: the old
  VM is powered on again;
- in place, a VM the guard before the launch would stop holds the replacement's name when the
  shutdown step starts: the old appliance is not shut down and keeps serving (since 0.11.6);
- in place, such a VM appears between the shutdown and the launch: nothing is launched and the old
  VM is powered on again;
- after a child, a VM of its name kept in another folder is gone, changed or unreadable: no later
  launch, shutdown or block of the run takes place, the row's own chain goes on, and the exit code
  is 1 (since 0.11.7; section 6);
- in place, the replacement is not powered on, or the old VM is not off, when the verification
  starts: nothing is sent to the addresses (section 9.2);
- with `-RenameOld`, the rename fails: nothing was shut down.

The next block starts only when every row of the block is done, or after a plain failure with
`-ContinueOnError`.

### Step 6. Resume, reports, exit codes

`-Resume <run folder> -Apply` re-reads the state files and continues: an exported, verified or
imported appliance is skipped after a live re-check; a deployed VM is verified again; an import whose
PUT was accepted goes on at the settle poll; a cycle row continues at its first step not done, and
both quiesce states are read again before a cut-over.

**Keep the run folders on a local disk of the computer which runs the script**, as the default
`~/UAG-Automation/runs/` is, not on a share. A resume deploys what its run folder holds and sends its
credentials where the run folder says, so whoever can write the folder decides both. "Only from a
run folder kept private", below, says what the script checks.

**What a resume takes from the run.** Since 0.10.1 every parameter the manifest recorded comes back,
in every mode, unless the resume gives it again: the mode, the workbook, the package path, the
switches (`-NoConsoleLog` among them), the browser of the sign-ins (`-Browser`, the kind of profile
`-SharedBrowserProfile`, `-BrowserProfileDir` or `-FreshBrowserProfile`, `-NoBell` and
`-SignInAnswerMinutes`; since 0.10.4 and 0.10.5), the folders, the waits, the two logs, the
Workspace ONE Intelligence files (name and path,
never the file's content, those answered at the question included) and, since 0.11.6, four more:
the sheet of the workbook (`-WorksheetName`, in every mode), the output folder (`-OutputRoot`, in
`Deploy` and `Cycle`, where it is read for the earlier exports of a row with no baseline, and only
when the folder exists on this machine), `-AllowNewest` (`Import`) and the names of the vault
secrets (`-SecretName`, `-RootSecretName`, `-AdminSecretName`; a name is no secret, and the secret
itself is never recorded; a name comes back only from a run folder restricted to the current
user, below). One note lists what came back:
`[resume] from the run, not given again: ...`. The passwords and credentials the rest of the run still
needs are asked for again (below), or read from the vault the run named. `-Apply`, `-Force` and
`-NoGuide` never come back; a resume gives them again where it wants them, since a resume on a
console may answer the questions its run had nobody for, and each run is confirmed on its own.
Another sheet given on a resume is refused (below). A row whose INI was prepared deploys from the
prepared INI of the run folder: the same placement, and no question a second time. A column or a
line added to the workbook since is not in this copy: since 0.11.6 one warning names each key the
row sets and the copy lacks (`the workbook row sets <keys>, and the prepared INI of the run folder
(<path>) does not carry it: the resume deploys the prepared INI as the run prepared it. ...`). To
prepare the row again from the workbook, delete this one file and resume, or start a new run. A
row whose own source is gone since (its kept INI, or the export its dry run read) deploys the
prepared INI as well, with one note (section 4.5). The workbook of a resume is the one of its run,
also when the settings file (section 3.7) names another (since 0.11.22). An
Intelligence file moved or deleted meanwhile stops the resume with an error naming the run's
`manifest.json`. A run folder
written by 0.10.0 keeps the Intelligence names only, and the parameter is passed again there. A run
folder written before 0.10.0 keeps the automatic hard stop it was started with, and a note says so.

**A resume keeps to the rows of its run (since 0.11.6).** A resume continues the rows its run
started with, and no other. A row selected now which the run never had is left out, with one
note, before anything is written for it: `[note] row 3 [UAG1] is not part of the run being resumed
and is left out: a resume continues the rows its run started with (UAG5). Start a new run for it.`
This is the case for a row added to the workbook since the run started, and for a row with a
blank `Environment` cell, which `-Environment Default` selects since 0.11.6 and a run of 0.11.5
left out. A row the run folder holds a state file for is a row of the run. A name given with
`-Only` follows the same rule; one matching no row of the run is refused (below).

`Import` has one exception, the rows its run reported as `SKIPPED` because the source holds no
export file for them. Such a run writes no record for the row, and nothing is ever sent to it, so
the resume reports it again in the same way (the `SKIPPED` table, the result `noJson`), as a fresh
run and 0.11.5 do. `-Only` on the resume may name such a row when the selection of the run, its
own `-Only` and `-Environment`, selected it. A row which has a file in the source and no record in
the run is still left out with the note: the resume would import it, and its run never planned to.

**A run started with 0.10.4, resumed with this version.** In 0.10.4 one browser for the whole
run was the default, so its manifest records no switch for it. A run started there with no
profile parameter is resumed with a browser per sign-in, the default of this version: every
sign-in left asks for the password and the second factor. Add `-SharedBrowserProfile` to the
resume to keep one browser for the rest of the run. A run started with `-BrowserProfileDir` or
`-FreshBrowserProfile` gets its parameter back as recorded. The question after a sign-in nobody
finished waits 10 minutes in such a resume, unless `-SignInAnswerMinutes` is given.

**Which warnings a resume prints (since 0.10.5).** The dry-run checks run again at every resume,
and before 0.10.5 every warning of every INI was printed again each time. Now a resume of
`Deploy` or `Cycle` prints the warnings of an INI only while its deployment is still to come.
For a row whose new VM is already deployed, the INI was judged before its deployment, and its
warnings are left out, on the console and in `errors.log`. One line under the warnings says so:

```text
  The INI warnings of 2 row(s) deployed earlier in this run are not repeated
  (UAG5, UAG6): each INI was judged before its deployment.
```

A row whose deployment is still to run, or still to be judged from its transcript, keeps its
warnings. An error is never left out: an INI which no longer passes its checks stops the resume,
deployed or not. The warnings left out are still on record, in `console.log` and `errors.log`,
where the process which deployed the row wrote them.

**What a resume asks for (since 0.10.4).** Only what the rest of the run needs. The script reads
where each row stands and asks accordingly:

| What is left for the selected rows | What is asked for |
|---|---|
| A deployment (a new VM is still to be created for a row) | Everything, as on the first run: root and admin for the new appliances (typed twice), each UEM console password, the vCenter credential. |
| No deployment; a new appliance still to verify, import into or put into service, signed in to with its local admin | The admin password of the new appliances, once, with no confirmation (it was set at the deployment). The vCenter credential. No root and no UEM password. |
| No deployment; every new appliance left signs in through the browser (its INI turns admin SAML on) | The vCenter credential only. The browser sign-ins come at their steps, as always. |
| Nothing (every row done) | Nothing. |

The plan says which case applies before the confirmation phrase, for example `Passwords: no
deployment is left in this run, so no root and no UEM password is asked for; no admin password
either (the new appliances left are signed in to through the browser).` One rare case asks late:
a new appliance whose INI turns admin SAML on and which answers with its local admin all the same
(its first boot still applying the INI, or admin SAML not enabled). The console then says so and
asks for the admin password once, at this moment; with no console the row fails with the reason
and names `-AdminPassword` and `-AdminSecretName`. And the safety net: a process which asked for
no password never starts a deployment. Should a row need one after all, it fails with nothing
shut down and nothing deployed, and the next `-Resume` asks for the passwords.

With `-NoVCenterCheck` the script makes no vCenter call of its own, so the vCenter credential has
one use left: the password OVF Tool logs in with, in the launch copy of each deployment still to
run. Since 0.11.6 such a resume asks for it only in the first case of the table; with no
deployment left it asks for no vCenter credential. A child the stopped run left behind is then
judged from its transcript alone, whatever credential the resume holds, and the detail of its
deploy step says `the replacement is not checked (-NoVCenterCheck)`.

Without `-NoVCenterCheck` a resume takes a vCenter credential while a row is not done, for the
script's own checks of the VMs (check 1, the check before an in-place verification). On a console
it asks; with nobody to ask and no deployment left it stops before any step, in words of its own
since 0.11.6: `A resume takes a vCenter credential while a row is not done, for the script's own
checks of the VMs where a step left has one (vCenter <host>; rows not done: <names>; no deployment
is left for these rows). Pass -VCenterCredential (or -VCenterCredentialByHost for a run naming
several vCenter servers). Nothing was done.` With a deployment still to run the error names OVF
Tool, as before.

A cycle started with the vCenter lookup which kept VMs of a new name in other folders (section 6,
"One rule on names") is not resumed with `-NoVCenterCheck` (since 0.11.7): the switch would leave
these VMs with nothing to keep OVF Tool off them, and the resume stops before anything is done with
`-Resume: -NoVCenterCheck (the run was started without it, and a resume of this run folder needs
the vCenter lookup to protect the VMs it kept for <rows>) contradicts the run being resumed, ...`.

**A run which read its passwords from a vault (since 0.11.6).** The vault names come back with the
run, and each secret is read where the table above says a password is needed, in place of the
question. A vault name taken back never makes the resume ask for more. (Reading a real vault is
not yet proven in the lab: `NOT-YET-PROVEN.md`.) The UAG local admin of
`Export`, `Verify` and `Import` follows the same rule: it is read, or asked for, only while a row
with `AuthMode` JWT or Basic is still to do, so a resume whose rows are all done reads no secret
and asks nothing.

**Only from a run folder kept private.** A manifest is a file like any other: whoever can write
into a run folder could name another secret of the vault in it, and an unattended resume would
read this secret and use it. So since 0.11.6 a resume takes the vault names back only when the run
folder is restricted to the current user at the moment of the resume, which the script checks on
the folder itself each time. The folder is on no share and is no link. On macOS and Linux it lies
on a local disk, belongs to the current user and gives the group and others no access at all (the
mode 700 the script sets), and on macOS it carries no access list entry either. On Windows it
inherits no entry from its parent, belongs to the current user (or to the Administrators group or
the system), and grants access to the current user alone. Whatever the script cannot read counts
as not restricted. A folder the script made and nobody opened up passes. Any other folder (on a
share, reached through a link, opened to a group) gives no name back, and one note says what to
do:

```text
  [note] the run folder is not restricted to the current user (it is on a share
  or is a link, another account has access to it, or its permissions could not
  be read), so the name of the vault secret its manifest records is not taken
  back: whoever can write a run folder could name another secret of this vault
  in it. Give -SecretName again on this resume to read the secret; else the
  resume asks on a console for what its rows need, and stops where nobody can
  be asked
```

With several names the note names each parameter, `Give -RootSecretName, -AdminSecretName again
on this resume to read the secrets`. The note never repeats the names the manifest holds. The
check runs on Windows, macOS and Linux with the offline tests of the project; a live resume from a
folder on a local disk and from one on a share has not been seen yet (`NOT-YET-PROVEN.md`).
Also since 0.11.6, the name of the local admin
secret (`-SecretName`) is written into the manifest of a new run only once the secret was read, so
a text the vault could not read as a name never stays in the run folder.

**The programs and the places of the run (since 0.11.22).** The same check now guards more
values of the manifest: the workbook, `-FromRun` and `-JsonFolder` of an import,
`-UagDeployScript`, `-OvfToolPath`, `-Browser` when it is a path, `-BrowserProfileDir`,
`-VCenter`, `-SkipCertificateCheck`, `-AuditLog` and `-ErrorLog`. They decide which programs the
resume starts, which hosts it signs in to and where the passwords go. From a private run folder they come back as before. From any
other folder:

- **On a console** the script lists the values (`Its manifest names, for this resume:`) and asks
  once, `Take these values back? (yes/no)`. Read them: is this the `uagdeploy.ps1` of the run, is
  this the vCenter? Only the whole word `yes` takes them.
- **With nobody to ask** (no console, or `-NoGuide`) they are not taken back. One note names them
  (`[note] the values the manifest of this run folder records for -UagDeployScript, -VCenter are not
  taken back. Give -UagDeployScript, -VCenter again on this resume where the run needs them`).
- **A resume which cannot do without a value stops before anything is done** and names it, after a
  `no` too: `-Resume: the run folder is not restricted to the current user, so whoever can write it
  could have changed what its manifest names. -Workbook is not taken back: give it again on this
  resume, ... Nothing was done.` This holds for the workbook, for the source of an import
  (`-FromRun`, `-JsonFolder`), and in a `Deploy` or `Cycle` for `-SkipCertificateCheck`: without it
  the run would take an appliance down for a new one whose self-signed certificate it then refuses.
  `-SkipCertificateCheck:$false` says the certificates are to be verified. A command line for a
  scheduler which resumes from a share therefore carries these parameters every time.
- **`-VerifyVCenterCertificate`** is a switch the manifest records too: resume a run started with it
  with the switch given again, since a changed manifest could leave it out.
- **In every resume from such a folder one warning says what the check cannot repair:** `[warn] the
  run folder is not restricted to the current user (...): whoever can write it decides what this
  resume deploys and where its passwords go (the prepared INIs, the OVA, the vCenter Server). ...`
  The prepared INIs, the OVA and the INI folder of the run are read as they stand. When in doubt,
  start a new run.

When the computer of the resume cannot read a secret it needs (SecretManagement missing, the vault
locked, another vault, a secret of another kind), what follows depends on whether somebody can be
asked:

- **On a console, without `-NoGuide`:** one note names the secret (as `(name hidden)` since
  0.11.9, unless `-ShowSecretNames`), and the question of 0.11.5 follows. `[note] the secret
  (name hidden) named in the manifest of the run being resumed
  (-SecretName) cannot be read on this computer (<reason>); the credential is asked for instead.`
  For the passwords of the new appliances the note starts `the root secret` or `the admin secret`,
  names `-RootSecretName` or `-AdminSecretName`, and ends `the password is asked for instead.`
- **With nobody to ask (no console, or `-NoGuide`):** the resume stops before any work. `the
  secret (name hidden) named in the manifest of the run being resumed (-SecretName) cannot be read on
  this computer (<reason>), and nobody can be asked for the credential here (no console, or
  -NoGuide). Give -SecretName again with a secret this computer can read, or run the resume on a
  console without -NoGuide, where the credential is asked for (a script passes -Credential).` For
  the passwords of the new appliances the error names `-RootSecretName` or `-AdminSecretName`, and
  `-RootPassword` or `-AdminPassword` as the way for a script.

The late question on a new appliance (above) reads the admin secret of the run first; when it
cannot, one note says so and the question follows, and with nobody to ask the row fails and names
the secret. A password or a credential given on the resume wins over the vault name of the run. A
vault name typed on the command line of the resume itself keeps the error of the vault, as before.
Since 0.11.9 every vault name prints as `(name hidden)`, in the error of the vault too (for example
`ERROR: -SecretName: The secret (name hidden) was not found.`), whether the vault can read it or
not, and `-ShowSecretNames` prints the names of the secrets the vault has read; 0.11.6 to 0.11.8 masked a name the vault could not read as
`********`. Unlock a SecretStore vault before an unattended resume, as before its first run.

**What a resume refuses.** Nothing is done, and the line names the reason, when the resume gives:

- `-InPlace`, `-RenameOld`, `-ManualCutover` or `-ImportAfterDeploy` with the other value than its
  run (in place, `-ManualCutover` is only noted, since it has no effect there);
- a `-Workbook` at another path whose content differs (the same content at another path is a note;
  an edited workbook at the run's own path is a note too, and its rows are read again);
- another sheet than the one its run read (`-WorksheetName`, since 0.11.6; sheet names compare
  without regard to letter case; a run folder written before 0.11.6 records no sheet, and a `.csv`
  has none, so nothing is compared there);
- in a resume of an `Export`, `-Redact`, `-AdminUIINI` or `-NoIni` with another value than its run
  (since 0.11.6): these switches decide what the exports of the run hold, and a later `Deploy`
  reads the manifest to judge whether they are fit to deploy from;
- in a resume of a `Verify`, `-InService` or `-ExpectRelease` with another value than its run
  (since 0.11.22): its rows were judged by the first value, and one result never mixes two;
- a row whose `Fqdn` differs from its state file;
- a row whose replacement the run launched under another VM name than the plan names now (since
  0.11.6): the `NewName` cell or the `name=` of the INI changed since, for a row the run holds no
  prepared INI for (a row with one deploys the name of its copy, and a changed cell draws a
  warning instead, above). A resume continues the replacement its run deployed and finds it by
  this name, so the name goes back into the `NewName` column or the `name=` of the INI. A row
  already done counts too. A row whose child could not even be started holds no launch, and takes
  a new name;
- an `-Only` name matching no row of the run.

The cure is the same each time: leave the parameter out, so the run's own value comes back, or
start a new run.

One refusal has another cure (since 0.11.22): an **empty state file** (`state/<Name>.json` of zero
bytes, after a full disk or a power cut). The script cannot tell where the row stands, says so, and
never takes the row for one not started, since its new VM may be running. Look at the appliance and
its VMs, then put the file back from a copy, or start a new run for this row. Since 0.11.22 a state
file is written next to its place and moved over it, so a stop in the middle of a write leaves the
state before.

**What a resume says before it starts.** Since 0.10.3 a resumed `Deploy` or `Cycle` no longer
speaks as a fresh run. It says where each row stands and what is left, read from the state files
of the run. The plan opens with a table, one line per row (the sample is an in-place cycle of two
rows in two blocks: the first row is in service, the deploy of the second failed and its old VM
was powered on again):

```text
  Resume: where each row stands and where this resume continues it, from the
          state files of the run:

  Name  So far                                  Continues at
  ----  --------------------------------------  ------------
  UAG5  in service                              nothing left
  UAG6  deploy failed, old VM powered on again  shutdown
```

`So far` is what the run did for the row. `Continues at` is the first step this resume runs for it.
Some values and what they mean:

| So far | Continues at | In plain words |
|---|---|---|
| `not started` | `export` | Nothing was done for the row. |
| `exported` | `shutdown` (in place) or `deploy` | The old appliance is saved and still serves. |
| `old VM off, replacement deploying` | `the judgment of its child, then the verification` | The run stopped while the child of this row ran. The resume first reads the child's transcript to see whether the deploy succeeded (section 9.7). |
| `deploy failed, old VM powered on again` | `shutdown` | The deploy failed and the old appliance was put back. The resume shuts it down again and deploys again. |
| `deployed, not verified` or `deployed, verification failed` | `verification` | The new VM exists; its seven checks run (again). |
| `verified, import pending` | `import` | The seven checks passed. The saved configuration is still to be put into the new appliance. |
| `imported, second verification pending` | `second verification` | The import is in. The checks run once more, on the imported configuration. |
| `verified twice, not in service` (in place) or `verified twice, cut-over pending` | `into service` or `cut-over` | Everything is checked. Only the last step is left: the new appliance taking the traffic. |
| `in service` (in place) or `cut over` | `nothing left` | The row is done. |

In place, the table `In place:` gains a column `Now`, for example `old VM off, replacement in
service`, `old VM powered on again, no replacement` or `old VM off, replacement deploying`, and the
line under it names only the old VMs still to shut down (`Each old VM still on (UAG6) is shut down
after its export, ...`). This is what the state files record, not a fresh look at vCenter; a row
the files cannot answer for reads `old VM to check in vCenter`. The `Blocks:` table counts only the
rows not done. A block whose rows are all done reads `done`, and a block with no upload left
reads, for example, `5 min (no upload left)`:

```text
  Block  Pair  Rows  Out of service together  About
  -----  ----  ----  -----------------------  ------
  1      A     UAG5  done
  2      B     UAG6  1 of 2                   16 min
```

The confirmation then counts what is left, each count with its names. A count of zero has no line:

```text
  About to CONTINUE the run started 2026-11-19 16:16:09 (2 appliances in 2
  blocks, the largest holds 1 row; 1 done):

    uag5-adm.example.test  ->  UAG5NEW  (done)
    uag6-adm.example.test  ->  UAG6NEW

  Left for this resume:
    - CREATES 1 virtual machine (UAG6NEW)
    - SHUTS DOWN 1 appliance being replaced (UAG6)
    - IMPORTS the saved configuration into 1 new appliance (UAG6NEW)
    - puts 1 new appliance INTO SERVICE on the old addresses (UAG6NEW)
  The number in the phrase counts every selected row of the run (2), the rows
  already done included.
  Type 'CYCLE 2' to continue (anything else cancels):
```

**The phrase is the phrase of the run.** It counts every selected row, done or not, exactly as
when the run started, so a resume of a run of four rows asks for `CYCLE 4` even when two rows are
done. A done row is marked `(done)` in the list above the counts.

During the resume, a line starting with `[resume]` says why something is not done a second time:

- `[resume] UAG5: done earlier in this run` and `[resume] block 1: nothing left to do`: the row,
  or the whole block, is finished; nothing runs for it.
- `[resume] export done earlier in this run` under a step heading: this step of the row is done;
  the row goes on at its next step.
- `[resume] no browser login for <names>: done earlier in this run`, or `: past its export in place
  (the old appliance is off, and its replacement has a sign-in of its own at its verification)`:
  no browser window opens for the old appliance of these rows, because nothing is left to do on it.
- `the child (pid <n>) of an interrupted run has ended; judging its transcript`, then `[OvfDeployed]
  <vm> (judged from the transcript after an interrupted run)` and `deployed; the verification
  follows`: the deploy of the stopped run succeeded, and nothing is uploaded twice.
- `[resume] deployed earlier in this run; the verification runs again`: the new VM was deployed
  by an earlier process of the run; its seven checks run again.

**How a run ends.** The last sections of the console are `Results`, `Next steps` and, when a row
is not done, `What failed`:

```text
  Results
  ----------------------------------------------------------------------------
  Name  Fqdn                   Step      Result  DurationSec
  ----  ---------------------  --------  ------  -----------
  UAG5  uag5-adm.example.test  export    ok             1.10
  UAG5  uag5-adm.example.test  shutdown  ok             0.10
  UAG5  uag5-adm.example.test  deploy    ok             0.00
  UAG5  uag5-adm.example.test  verify    ok             1.70
  UAG5  uag5-adm.example.test  import    ok             0.70
  UAG5  uag5-adm.example.test  verify2   ok             1.10
  UAG5  uag5-adm.example.test  cutover   ok            10.10
  UAG6  uag6-adm.example.test  export    ok             0.20
  UAG6  uag6-adm.example.test  shutdown  ok             0.00
  UAG6  uag6-adm.example.test  deploy    failed         0.00
  UAG6  uag6-adm.example.test  restore   ok             0.00

  Done.
    Steps OK or skipped:                            10
    Steps failed, not settled or with differences:   1
    Rows for review:                                 0
    Rows needing action:                             0
    Rows not attempted:                              0
  Rows: 1 of 2 in service (done); 1 not done (failed, for review, needing
        action or not attempted).
  Run folder: /home/admin/UAG-Automation/runs/20261119-120000-cycle
    Summary:     summary.txt (what ran, where each row stands, what is next)
    Console log: console.log (what this console showed)
    Error log:   errors.log (every failure and warning, with its stage)
```

(The sample comes from a test with stand-in appliances, hence the short durations.) The table has
one line per step of each row. The first two figures count steps; the three `Rows ...` figures and
the `Rows:` line count appliances, and only a cycle prints them (the other modes print `Steps not
attempted` when there are any). After a resume the table lists the steps of the whole run, with a
column `Process` reading `earlier` for the steps an earlier process ran, and one more figure,
`Steps of earlier processes of this run`:

```text
  Name  Fqdn                   Step      Result  DurationSec  Process
  ----  ---------------------  --------  ------  -----------  -------
  UAG5  uag5-adm.example.test  export    ok             0.80  earlier
  UAG5  uag5-adm.example.test  shutdown  ok             0.10  earlier
  UAG5  uag5-adm.example.test  deploy    ok             0.00  earlier
  UAG5  uag5-adm.example.test  verify    ok             1.70
  UAG5  uag5-adm.example.test  import    ok             0.80
  UAG5  uag5-adm.example.test  verify2   ok             1.30
  UAG5  uag5-adm.example.test  cutover   ok            10.10

  Process: 'earlier' marks a step an earlier process of this run ran, read
           from the state file of its row. Its duration is the one the earlier
           process wrote into its results; it is empty where none was written.
```

For a cycle, the closing `Next:` line follows the result. With every row in service it says what
state the replaced appliances are in and how long to keep them. With some rows in service it speaks
of `the appliances replaced by the <n> row(s) in service` and names the resume. With no row in
service it reads `Next: no row is in service, so no replaced appliance is kept for a soak period
yet; 'What failed' below says where each row stands, what was put back, and what to do; -Resume
-Apply continues an unfinished row at its first step not done.`

**The section `What failed`.** It is printed last, so it is what stands on the screen when the
run is over. It has one block per row not done, and then the command to resume:

```text
  What failed
  ----------------------------------------------------------------------------
  UAG6: failed at deploy
    Reason:  exit code 1. Transcript: deploy/UAG6/UAG6NEW.transcript.txt
    Open:    deploy/UAG6/UAG6NEW.transcript.txt
    Says:    Error: Invalid target datastore specified (NoSuchDatastore).
             Completed with errors
    Restore: ok: 'UAG6' powered on again (the replacement is absent); -Resume
             shuts it down again and deploys
    Next:    fix the cause, then resume (the command below): the row continues
             at its first step not done.

  To resume (the passwords and credentials still needed are asked for again):
    ./UAG-Automated-Deploy.ps1 `
        -Resume '/home/admin/UAG-Automation/runs/20261119-120000-cycle' `
        -Apply
```

| Line | What it says |
|---|---|
| `<Name>: failed at <step>` | Where the row stands: `failed at`, `for review after`, `action needed at`, or `in progress, last step ...` for a row the run was stopped inside. |
| `Reason:` | Why, in the words the step recorded. For a row in progress the label is `Last:`. |
| `Open:` | The one file to open first, by its path under the run folder: the transcript of the child for a deploy, the diff for an import, `checks.json` for a verification, `cutover.txt` for the cut-over, else the state file of the row. |
| `Says:` | Only for a failed child: the lines of its transcript naming an error, at most four. The words are the child's own (here an example of OVF Tool refusing a datastore). The same lines are printed under the `[FAILED]` line of a child which ran in a window of its own, after `Its transcript says:`, because the window is gone by then. |
| `Restore:` | In place: what the script did to put the old appliance back. |
| `Old VM:` | In place, for a row whose old VM this run powered off and nothing has put back: a row stopped in its middle, a row needing action, or a row which failed after its shutdown. The line says since when the old VM is off. |
| `Next:` | What to do. |
| `Not attempted: UAG7, UAG8 (the run stopped before these rows started; the resume below picks them up)` | One line for the rows the run never started. Their old appliances are untouched. |
| `To resume ...` | The exact command. Copy it; the passwords and credentials the rest of the run still needs are asked for again (a resume with no deployment left asks for no root and no UEM password). |

A run stopped before its end (Ctrl+C, or an error which ended the run) closes with a section `Run
stopped` in place of these: one line saying why (`[stopped] The run was stopped before its end
(Ctrl+C in its console). What the run did so far is recorded; the rows not done:`), the same
blocks, the command to resume and the three record lines.

**The results of the rows.** What each result means:

| Result of a row | What it means | What the administrator does |
|---|---|---|
| `done` / `[verified]` | The row reached the end of its mode. | Nothing. |
| `skipped` | A resumed run found the row done earlier and checked it live. | Nothing. |
| `failed` / `[FAILED]` | A step stopped the row. The script put things back where it could; side by side, the old appliance still serves. | Read the line, fix the cause, `-Resume`. |
| For review | An import read back with differences (`<Name>.diff.txt`). The cycle stops after the block. | Read the diff. If it is acceptable, `-Resume` goes on. |
| `[action needed]` | The script cannot tell the state is safe: for example both VMs exist, a guest shutdown may still finish, a child still runs, or an old appliance is still quiesced from the drain. The cycle stops after the block. | Do the by-hand steps the line names, then `-Resume`. |
| `notAttempted` | The run stopped before this row started. The old appliance is untouched. | `-Resume` once the cause is fixed. |
| `superseded` (in `results.csv` and in the state file) | In place: the step was done for an earlier replacement of this row, which was later found off or gone. The record is kept and no longer counts; the step runs again for the new VM (section 9.2). | Nothing. |

**The records of the run folder: open `summary.txt` first.** After a run, and above all after a
failure, the run folder answers every question about it. Since 0.10.3 one file tells which other
file to open:

| File | The question it answers |
|---|---|
| `summary.txt` | What ran, where does each row stand, what failed and what is next? Start here. |
| `console.log` | What did the console show? Every line, colors removed, secrets masked; a resume appends. |
| `errors.log` | Which failures and warnings were raised, at which stage, with which stack? |
| `results.csv` | Which steps ran for which appliance, with which result, duration, evidence and detail? |
| `results.json` | The same rows for a program. |
| `run.log` | What did the run do, and when? One short line per event. |
| `manifest.json` | What was started: the mode, the workbook, the parameters, the rows (never a secret). |
| `state/<Name>.json` | Where does one appliance stand? Every step with its result, time, detail and files. |
| `export/<Name>/` | What was the configuration of the appliance? The export: the record and the rollback. |
| `deploy/<Name>/` | What did `uagdeploy.ps1` and OVF Tool say? The transcript of the child; the prepared INI. |
| `verify/<Name>/` | Which check passed or failed, on which evidence? `checks.json`, the stats, the health URL. |
| `import/<Name>/` | What did the import change? The backup before the PUT, the response, the read-back, the diff. |

`summary.txt` carries this same table at its end. A dry run has no run folder and writes none of
these files.

**`summary.txt`** is one page of plain text, made to be read in any editor and attached to a
ticket. It starts like this:

```text
UAG-Automated-Deploy.ps1 0.11.7: summary of a run
=================================================
Mode:       Cycle
Run folder: /home/admin/UAG-Automation/runs/20261119-120000-cycle
Started:    2026-11-19 12:00:00, by admin on ADMIN-PC, with version 0.11.7
Written:    2026-11-19 12:00:16, on ADMIN-PC, by the process which started the run
Why:        the run ended: some rows are not done; exit code 1.
Rows:       2 (1 done, 1 failed)

The rows
--------
  Name  Result  Last step     Time
  ----  ------  ------------  ----
  UAG5  done    cutover (ok)  14 s
  UAG6  failed  restore (ok)  0 s
```

Then follow `What failed, and what to do next` (the blocks of the console section), `To resume`
(the command), the parameters of the run as the manifest records them (no password and no
credential), and the table of files. The file is written again at every end of a run and by every
resume; its `Written:` line says when and by which process. Read it before sending it on: it
holds no secret, but it names the appliances, the vCenter user and the folders (section 15.5).

The other records:

- **`console.log`** keeps every line the console showed, from the first one, without the colors. Its
  first line names the script, its version, the date, the computer and the process. A question and
  its typed answer are one line (`Type 'CYCLE 2' to continue (anything else cancels): CYCLE 2`). A
  password is logged as the word `(hidden)`, never as asterisks (`Password for user admin:
  (hidden)`). A progress line of OVF Tool, which the console rewrites in place, is logged once, in
  its last state. A resume appends under a header line of its own (`... console log of a resume of
  the run, <date and time>, ...`). Two things are not in it: a child
  running in a window of its own (its transcript under `deploy/<Name>/` is the record), and the
  error output of a child in this console. **`-NoConsoleLog`** keeps no `console.log`; the switch is
  recorded in the manifest, so a resume keeps none either.
- **`errors.log`** is the error log, on by default since 0.10.3: every failure and warning with its
  stage, and the stack of an error. Each line starts with the time, the tag `[ERROR]` and the
  stage; a line which goes on with `[warn]` is a warning, whatever its first tag says. A resume
  raises the warnings of the checks again, so they stand once per process; since 0.10.5 the
  warnings of an INI whose row is already deployed are the exception and stand once, where the
  row was deployed. A file holding its
  header line alone means nothing failed and nothing was warned about. **`-ErrorLog <path>`** names another file (or a folder, which gets
  `uag-automated-deploy-errors.log`); `errors.log` is then not written. A dry run writes an error
  log only when `-ErrorLog` is given.
- **`results.csv` and `results.json`** hold one row per appliance and step: `Name`, `Environment`,
  `Fqdn`, `Step`, `Result`, `DurationSec`, `Evidence`, `Detail`, `Timestamp` and, since 0.10.3,
  `Process`. After a `-Resume` they hold the whole run: the steps of this process read `this`, the
  steps an earlier process ran read `earlier`. A state file keeps no duration, so the `DurationSec`
  of an earlier step is the one the earlier process wrote itself. When the earlier process was
  killed before it could write its results, the cell is **empty**: empty means "not known", never
  zero. In `results.csv` a cell which starts with `=`, `+`, `-` or `@` has an apostrophe in front
  (since 0.11.22), so a spreadsheet shows it as text and never runs it as a formula;
  `results.json` holds the text as it is. Each step is listed with its latest attempt: a failed deploy which a resume ran again shows
  the second attempt; the first one remains in `console.log`, `errors.log` and `run.log`.

**Ctrl+C and a hard kill, in plain words.**

- **Ctrl+C in the main console** stops the run in an orderly way. Before it leaves, the script
  closes the sign-in browser of a run which has one (`-SharedBrowserProfile`: its temporary
  profile is deleted; `-BrowserProfileDir`: its folder is kept; section 7.5),
  writes the results and `summary.txt`, prints `Run stopped` with the rows not done and the command
  to resume, and closes `console.log`. A child in this console is stopped with the run; since 0.11.22 the script then takes
  the passwords out of its transcript and deletes the `.cfg` of Omnissa's package, as after a child
  which ended by itself, prints `[stopped] <vm>: its child was ended with the run; look for a
  half-made VM of this name in vCenter`, and records the row as failed at `deploy`. A child in a
  window of its own runs on to its end; the console names its files, and a `-Resume` on the same
  computer picks it up once the window has closed (section 9.7). After Ctrl+C the exit code is
  PowerShell's own, so a scheduler cannot tell such a stop from a good run by the exit code; the
  `Why:` line of `summary.txt` can.
- **A hard kill** (the console window closed, the process ended from outside, a power cut) gives
  the script no chance to write anything more. `console.log`, `errors.log`, `run.log` and the state
  files hold everything up to this moment, since each is written as it happens. There is no
  `summary.txt` of the killed process (one left by an earlier process of the run is out of date,
  and its `Written:` line shows it), and no results. `-Resume` builds the complete results again
  from the state files; the steps of the killed process then have an empty duration. A sign-in
  browser open at this moment is left open, and its profile folder is left on the disk: with
  `-SharedBrowserProfile` or `-BrowserProfileDir` the browser of the run, by default the browser
  of a sign-in in progress. Close the window by hand (section 15.9 says what to delete).
- Either way nothing is lost which a resume needs: the state files are written step by step.

Exit code 0 when every selected appliance reached the mode's final state, 1 when any failed, did not
settle or read back with differences (a cycle: when any row is not done), 2 when nothing was
selected (every row disabled or filtered out, or a workbook with no filled row) or the confirmation
phrase was canceled. A record which cannot be written (a full disk, a file locked by another program) is
one `[warn]` line and changes neither the exit code nor the result of the run.
`-AuditLog` appends one key=value line per run, and is written only when the parameter is given.
`-AuditLog` and `-ErrorLog` accept `~` and paths relative to the current folder, and a resume writes
to the same logs.

## 6. Use cases: which setup calls for which run

No two fleets are set up alike. The load balancer, DNS, the VM folders of vCenter, the rules for VM
names and the rights of the vCenter account differ from one organization to the next. This section
starts from the setup and says which run fits it. Each case gives the recipe (the mode, the
switches, the workbook columns with example values, and the steps done by hand in vCenter, in their
order), then what to watch for: the limits, the console text of a refusal, and what has not yet run
on a live system.

**Three choices make up every case:** what happens to the old appliance, which decides the mode;
the name of the new VM; and the VM folder of the new VM.

**Choice 1, the old appliance.**

| Mode | The old appliance | The new appliance |
|---|---|---|
| `-Mode Deploy` | Untouched: nothing is exported, shut down, renamed or moved. | Addresses of its own. An address which already answers stops the dry run. |
| `-Mode Cycle`, side by side (the default) | Exported, then kept running. It is quiesced once its replacement answers 200, and stays up, quiesced, for the soak period (section 9.1). | Addresses of its own, made members of the load balancer's pool ahead of the run. |
| `-Mode Cycle -InPlace` | Exported, then shut down through vCenter, and kept powered off as the rollback (section 9.2). | The addresses of the old one. The pool and DNS do not change. |

**Choice 2, the name of the new VM.** The `NewName` cell of the row, else the `name=` of its INI
(section 4.1). A new name is the rule. Only in place does the script itself make room for the old
name: with `-RenameOld` the old VM is first renamed to `<its name>-old` and kept (section 9.8);
with `-AllowOverwrite` OVF Tool deletes it, after its export and its shutdown (section 9.2). Since
0.11.7 in place a third way needs no switch: the new VM goes to another VM folder than the old one
(a column `[General] folder`), and the old VM keeps its name in its own folder as the rollback
(section 6.7; not yet proven in the lab). In the
other modes the old VM is renamed by hand before the run (section 6.2). In `Deploy`
`-AllowOverwrite` lets the old name through too, but OVF Tool then powers off and deletes a VM
which may still be serving, with nothing exported first and nothing put back after a failure
(section 6.8). Side by side the old name never goes through (since 0.11.6): the dry run refuses a
new VM named like the VM it replaces (`VmName`, else `Name`), with or without `-AllowOverwrite`
and under `-NoVCenterCheck` too, since the cycle promises the old appliance keeps serving:

```text
  row 2 [UAG3]: the replacement would take the VM name 'UAG3', the name of the VM it replaces
  (the Name of the row; VmName is blank). Side by side the old appliance keeps serving until its
  cut-over, and uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power the
  serving appliance off and delete it. This is refused with or without -AllowOverwrite and
  -NoVCenterCheck. Give the replacement a name of its own (the NewName column, or name= of its
  INI), or name the old VM in the VmName column by the name it carries in vCenter (renamed there
  first, when it carries this one), or replace the appliance in place with -InPlace -RenameOld
  (the INI then takes the addresses of the old appliance)
```

The same holds in every cycle, in place too, for the old VM of any other enabled row of the
workbook, whatever `-Only` and `-Environment` select. A row whose INI targets another vCenter
Server than the new VM takes no part: OVF Tool replaces a VM in the vCenter of its target only.
Under `-NoVCenterCheck` no lookup backs the rule, so there every row with a `Name` counts, enabled
or not, and for a row outside the run both names it gives a VM: its old VM (`VmName`, else `Name`)
and the VM of its own deployment (a filled `NewName`, else the `name=` of its INI). The refusal
names the ways on for its case: a name of its own for the new VM; the `VmName` cell of the other
row (or its `NewName` cell, for a name of its deployment), when vCenter shows its VM under
another name; the other row left not enabled until the cycle is done, when it describes the
appliance this cycle creates; or the run without `-NoVCenterCheck`, where vCenter decides.

And in every cycle `-AllowOverwrite` replaces a VM only when it is powered off. Side by side a
running VM under a new name may be an old appliance the workbook names otherwise than vCenter
does; in place it is another VM than the one the cycle shuts down, and may serve as the appliance
of another row, or of none. So it stops the dry run whatever the switch (in place the switch
still covers the old VM of the row itself, and the VM a restore of the row recorded).

**Choice 3, the VM folder of the new VM.** The first line of this table which holds for the row
decides:

| When | The new VM goes into |
|---|---|
| A workbook column headed `[General] folder` holds a value for the row | This folder. |
| Else, the INI names a `folder` | This folder. |
| Else, no `target` is named, neither in the INI nor in a column `[General] target` | The VM folder of the old VM (`VmName`, else `Name`), read from vCenter with the rest of its placement when the run makes its plan. On a console an `n` at the placement question offers the folders of the datacenter as a numbered list instead (section 11.1). |
| Else: a `target` is named, and no `folder` | The top level of the datacenter. |

A folder is written as a path under the datacenter, the way "VMs and Templates" of the vSphere
Client shows it below the datacenter: `UAG/Prod`. It must exist: the script creates none, so
create it first. Since 0.11.6 the dry run of `Deploy` and `Cycle` looks for a folder named in the
INI or in a column (the first two lines of the table) in the datacenter the `target` names, with
the vCenter account of the run:

- Found: one line under the `vCenter` table, `VM folder: 'UAG/Prod' ([General] folder) exists in
  datacenter 'DC1' of vCenter vc.example.test (row UAG1)`.
- Not there, or hidden from the account: the dry run stops before anything is created or shut
  down, `[UAG1.ini] [General] folder 'UAG/Prdo' is not in vCenter vc.example.test: datacenter 'DC1'
  holds no VM folder 'Prdo' inside 'UAG' which the vCenter account of this run can see, so OVF Tool
  would stop at the deployment. Create the folder in vCenter first, or correct ...`. Up to 0.11.5
  OVF Tool met the wrong path at the deployment, in place after the old appliance was shut down.
- The names compare as written: `uag/prod` for `UAG/Prod` is not found, and the line says
  `(vCenter spells it 'UAG')`. Whether OVF Tool would take the other spelling is not proven yet.
- When the script cannot tell (a datacenter it does not find by the name in the `target`, two
  datacenters of one name, a call refused, two folders of one name side by side), a warning says
  why, and the row goes on.

A folder the script read from vCenter itself (the folder of the old VM, or one chosen from the
numbered list) is not looked for a second time. `-NoVCenterCheck` checks no folder.

**What the script never does in vCenter.** It creates no folder, moves no VM from one folder to
another, and deletes no VM. These are done by hand in the vSphere Client, and each case below says
when. They need rights the account of the run may not hold (creating a folder, moving a VM,
removing a VM): the vSphere team grants them, or does the work itself. The script's own calls to
vCenter read the inventory. In place they also shut the old VM down and power it on again in a
restore, and `-RenameOld` renames it (and renames it back in a restore).
OVF Tool is another matter: Omnissa's `uagdeploy.ps1` starts it with `--powerOffTarget
--overwrite`, so a VM of the new name where OVF Tool deploys is powered off and replaced: by the
options, a VM of the name in the VM folder the new VM goes to (`--vmFolder`, from `[General]
folder`; with no folder, the top level of the datacenter). A VM of the name in another folder is
read as left alone (read from the stock script and the OVF Tool options, not yet proven in the
lab). The script
lets this happen in three cases only: with `-AllowOverwrite`; with `-NoVCenterCheck`, where no name
is looked up at all; and on the resume of a cycle, for the half-made VM which the row's own failed
attempt left under the new name (since 0.11.6 only when the run folder shows a launch for the row,
and in place only the VM a restore of the row recorded). Since 0.11.6 never in a cycle for an old
VM it keeps: a new VM named like the old VM of an enabled row (its `VmName`, else its `Name`) is
refused in every cycle, side by side also for the row's own old VM, and in a cycle
`-AllowOverwrite` covers only a VM which is powered off (in place also the row's own old VM).
Under `-NoVCenterCheck` the names the workbook gives the VMs of its rows are the one guard left,
so they must be the names vCenter shows.

**One rule on names, in every case.** vCenter lets two VMs carry one name in two different VM
folders, and since 0.11.7 the script follows it: the name of a new VM is checked in the VM folder
it goes to (choice 3 above), no longer in the whole vCenter. The whole vCenter is asked first, so a
name nobody holds costs no further request. When vCenter holds the name, the script asks vCenter
which of these VMs it lists for the folder of the new VM:

- **A VM of the name in this folder** is an error of the dry run, as before: `a VM named '<name>'
  exists in vCenter <host> (power state <state>); uagdeploy runs ovftool with --powerOffTarget
  --overwrite and would replace it. Use a new name, or pass -AllowOverwrite.`, with one more line
  naming the folder, `'<name>' is taken in the folder '<path>' of datacenter '<dc>', the folder the
  new VM goes to, or in a folder below it: vCenter lists <ids> for this folder ...`. In a cycle
  (since 0.11.6) a VM of the name which the switch may not replace gets a longer line in its
  place, which says why `-AllowOverwrite` does not help there (section 13.4): side by side a VM
  which is the old VM of a row or which is not powered off, in place a VM which is not powered off
  and is not the old VM of the row. In a run with `-RenameOld` the short line ends `Rename or
  remove it in vCenter, or give the replacement another name (the NewName column, or name= of its
  INI).`, since `-AllowOverwrite` is refused there.
- **A VM of the name in another folder** is a note, not an error: `Name free` reads `yes (N
  elsewhere)` in green, and one line names each such VM, `[<ini>] '<name>' is free in the folder
  '<path>' of datacenter '<dc>', the folder the new VM goes to. vCenter holds the name elsewhere,
  and none of these VMs is replaced: <id> (<state>) in another folder of datacenter '<dc>'`. Such a
  VM is never replaced, `-AllowOverwrite` or not, and the run keeps an eye on it: right before the
  launch the name is looked up again in the folder (a folder renamed, moved or gone since the dry
  run stops the launch or makes the whole vCenter decide), and after the child each such VM is read
  by its id. One gone, changed or unreadable fails the step `untouched` and stops every later
  launch and shutdown of the run (section 13.6). Side by side the old VM of a row still counts
  wherever it sits (choice 2 above).
- **When the folder cannot be read without a doubt** (vCenter 6.5 to 6.7, a target naming no
  datacenter plainly, two folders or datacenters whose names differ in letter case only, a request
  which fails), the whole vCenter decides, as up to 0.11.6, and one line under the `vCenter` table
  says why: `Name free of row <name>: checked in the whole vCenter, since <reason>`.

**Not yet proven in the lab.** The note rests on one reading of OVF Tool, from Omnissa's
`uagdeploy.ps1` and the options of OVF Tool: a VM of the name in another folder is left alone. No
live run has shown it yet (`NOT-YET-PROVEN.md`, 117-1). The
administrator can try it on throwaway VMs: a powered-off throwaway VM in one folder, and one `Deploy`
row under its name into another folder (a column `[General] folder`); the step `untouched` of the
run and the vSphere Client then show whether the throwaway VM stayed. Until the reading is proven,
a VM which must not be lost is better given a name no other VM of vCenter carries.
Whether vCenter lists for a folder the VMs of the folders below it is not known either: if it does,
a VM of the name in a folder below the folder of the new VM blocks the name, and the taken line says
`or in a folder below it`. So an "old" folder belongs beside the folder of the fleet, never inside
it (`UAG/Old` beside `UAG/Prod`, not `UAG/Prod/Old`).

An error of this kind
stops the whole run, not only its row: the dry run lists every such error and ends with `<n>
pre-deployment error(s). Nothing was deployed.`, and no row goes on until the name is free or the
row is left out (`-Only`). Two VMs under the name of the old VM of an in-place row still stop the
dry run (section 6.7), and side by side a new VM never takes the name of the VM it replaces.

**The cases at a glance.**

| Case | The old VMs end | The new VMs get | The run | On a live system |
|---|---|---|---|---|
| 6.1 A vCenter account limited to some folders, datastores or hosts | As the run of the case says | The folder, the host and the datastore the account may use | Any mode, with the placement written into the INI or the workbook | Not yet with such an account |
| 6.2 The same names, the old VMs renamed | Renamed `<name>-old`, powered off, in their folders | The old names, in the old folders | `Cycle -InPlace -RenameOld` | Not yet |
| 6.3 New names, the old VMs kept | Under their names | New names, in the old folders | `Deploy`, `Cycle` or `Cycle -InPlace`, with `NewName` | `Deploy` with `NewName` and the old VM's folder: yes. In place with new names from the INI's `name=`: many times. A cycle with `NewName` and the old VM's folder: not yet |
| 6.4 The names kept, the old VMs moved to an "old" folder | Under their names, in the "old" folder | New names, in the old folders | As 6.3, then a move by hand | The run of 6.3 in `Deploy` only; the move is by hand |
| 6.5 The old VMs renamed and moved, the old names in the old place | Renamed `<name>-old`, in the "old" folder | The old names, in the old folders | `Cycle -InPlace -RenameOld`, then a move by hand | Not yet |
| 6.6 The old VMs left as they are, new names in a "new" folder | Under their names, in their folders | New names, in the "new" folder | Any mode, with `NewName` and a column `[General] folder`; the folder made by hand first | The column not yet |
| 6.7 The old VMs renamed where they are, the old names in a "new" folder | Renamed `<name>-old`, in their folders; since 0.11.7 also under their names | The old names, in the "new" folder | `Cycle -InPlace -RenameOld` with a column `[General] folder`, or since 0.11.7 `Cycle -InPlace` with the column alone; the folder made by hand first | Not yet; the reading of OVF Tool behind 0.11.7 not yet proven in the lab |
| 6.8 Other scenarios | | | Short recipes | |

The examples use the names of the other sections of this guide (`UAG1` to `UAG9`, `example.test`)
and assume `$vc` holds the vCenter credential (section 1.1, step 10, or Step 3 of section 5). Every
command is a dry run until `-Apply` is added, and an apply adds `-SkipCertificateCheck` for the
self-signed certificate of a new appliance. Where an INI lacks `source` or `target` (an INI made
from an export lacks both), `-OvaPath` and `-VCenter` are added as in step 11 of section 1.1, or
the questions for the OVA and the vCenter are answered on the console. On a console a target built
from a placement also brings the question for the vCenter folder above the datacenter, once per
datacenter (unless `-DatacenterFolder` is given): this is not the VM folder, and Enter (the top
level) is the answer unless the vSphere Client shows the datacenter inside a folder.

### 6.1 The administrator is limited in vCenter to some folders, datastores or hosts

**The setup.** The vCenter account of the run may see or use only part of vCenter: some VM folders,
some datastores, some ESXi hosts or clusters. The rest is hidden from it, or read only.

**What the script does.** Two programs use the account:

- The script reads with it: the VM names, the placement of the old VM, check 1 of the verification.
  In place it also shuts the old VM down and powers it on again in a restore; with `-RenameOld` it
  renames the old VM, and renames it back in a restore.
- OVF Tool, started by `uagdeploy.ps1`, logs in with the same account and creates the new VM: in the
  VM folder of `[General] folder`, on the cluster or host of `target`, on the datastore of `ds`,
  with the port groups of the network keys. Then it powers the new VM on.

Section 7.3 lists the rights both need. The placement discovery sees only what the account may see.
An object hidden from it reads `not found` in the placement shown on the console, or brings a note
such as `no VM named '<name>' in vCenter <host> (or the vCenter account cannot see it)`. A row which
then still lacks `target` or `ds` is refused: `[General] target is missing`, `[General] ds is
missing (uagdeploy.ps1 exits without it)`.

**The recipe: write the placement down.** With such an account the dependable way is to name every
vSphere key instead of having it discovered: in the INI, or in override columns of the workbook
(section 4.4). One row of a new appliance, on addresses nobody uses (those of its INI, or the
override columns `[General] ip0` and `[General] ip1`), shown here as column and value:

| Column | Value |
|---|---|
| `Fqdn` | `uag7-adm.example.test` |
| `Name` | `UAG7` |
| `IniFile` | `UAG7.ini` |
| `Enabled` | `Y` |
| `NewName` | `UAG7-2609` |
| `[General] target` | `vi://svc-uagdeploy%40vsphere.local@vc.example.test/DC1/host/Cluster1/esx2.example.test` |
| `[General] folder` | `UAG/Prod` |
| `[General] ds` | `DS-UAG-01` |
| `[General] netInternet` | `DMZ-Internet` |
| `[General] netManagementNetwork` | `DMZ-Mgmt` |

The `target` names the vCenter, the datacenter, the cluster and, for an account limited to some
hosts, the ESXi host; `folder` the VM folder; `ds` the datastore; the two network keys the port
groups of the Internet and the management network adapters.

The order of work:

1. The vSphere team gives the account its rights (section 7.3) and names the datacenter, the
   cluster or host, the VM folder, the datastore and the port groups the account may use.
2. The administrator copies these names exactly from the vSphere Client into the columns or the
   INI. Of the names typed in, the dry run checks the VM folder (since 0.11.6, choice 3 above); the
   cluster, the host, the datastore and the port groups are checked by OVF Tool only.
3. The dry run below, with `-NoPlacementDiscovery`: nothing is then filled from whatever the
   account happens to see, and a missing `target` or `ds` is an error (in place a missing network
   key too). `-OvaPath` names the OVA; without it a console asks for the OVA once, and with no
   console a missing `source` is an error as well. Its `Prepared INI for UAG7` block names each
   value with its column, the `vCenter` table reads `yes` under `Name free`, the line under it
   reads `VM folder: 'UAG/Prod' ([General] folder) exists in datacenter 'DC1' of vCenter
   vc.example.test (row UAG7)`, and the last line is `DRY RUN: nothing was created.`
4. The same command with `-SkipCertificateCheck -Apply`, for this one row, which replaces nothing:
   a right the account lacks shows only when OVF Tool runs, and here it costs nothing.
5. Then the runs of the fleet, as the other cases of this section say.

```powershell
./UAG-Automated-Deploy.ps1 -Mode Deploy -Workbook ./uags.xlsx -Only UAG7 `
    -IniFolder ./ini -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `
    -OvaPath ~/uagdeploy-2609/euc-unified-access-gateway-26.09.0.0-12345678_OVF10.ova `
    -PackageRelease 26.09 -VCenterCredential $vc -NoPlacementDiscovery
```

**Rules for the values written by hand.**

- **A target written by hand turns the folder search off.** The script reads the VM folder only for
  a target it builds itself. So with a `target` in the INI or in a column, `[General] folder` is
  written too. Without it OVF Tool creates the VM at the top level of the datacenter, where such an
  account may not be allowed to create anything.
- Write a target the way the script writes one: the `@` of the user as `%40`, a blank in a name as
  `%20`. The user of the target is the user of the run's vCenter credential; when the two differ,
  the dry run warns (section 7.4). A target cell holding a password is refused, and the cell is not
  shown.
- The folder is written plainly, with no percent signs: `UAG/Prod`.
- On a cluster with DRS on, a target the script builds ends at the cluster, and the numbered lists
  ask for no host. An account limited to some hosts of such a cluster writes the target with the
  host, as in the example.

**Watch for.**

- The dry run proves the reading rights only. Whether OVF Tool may create the VM in the folder, on
  the host and the datastore and with the port groups shows at the apply, as OVF Tool's error in the
  child. In place this comes after the old appliance is shut down, and the restore then powers the
  old VM on again (proven live, with a datastore OVF
  Tool refused).
- `yes` under `Name free` means no VM this account can see holds the name. A VM in a folder hidden
  from the account is not seen.
- A VM folder hidden from the account reads as missing: since 0.11.6 the dry run stops at a folder
  of `[General] folder` the account cannot see (`... holds no VM folder '<name>' ... which the
  vCenter account of this run can see ...`). OVF Tool logs in with the same account, so it would
  most likely fail there too. In place no switch passes it (`-NoVCenterCheck` is refused there):
  the account needs read access on each folder of the path. Whether the check is right for every
  such account is a lab question still open.
- With the placement discovery and such an account, three things can go wrong. They were found by
  reading the code, and none was tried in a lab: an account which sees an ESXi host but not its
  cluster gets a target without the cluster (`.../DC1/host/<host>`, the form for a host in no
  cluster); an account which may not see the folders above the old VM's own folder can make the
  script read the VM as sitting at the top level of the datacenter; and the numbered lists offer
  the datastores and port groups of the whole datacenter, not only those the chosen host reaches.
  Writing the keys down avoids all three.
- **Two accounts, when the policy asks for it.** The script's own calls use `-VCenterCredential`.
  With `-OvfToolPrompts` no launch copy is written, and OVF Tool asks in this console for the
  password of the user its `target` names (section 7). So a read-only account can serve the script
  and a second account OVF Tool, in a `Deploy` or a side-by-side `Cycle`; in place the script's own
  account also powers the old VM off and on. A target the script builds names the script's user,
  so this needs a target written by hand, and the folder with it. The dry run still warns about
  the user of the target and the user of the credential differing; with `-OvfToolPrompts` the
  warning does not apply. `-OvfToolPrompts` runs one child at a time, and an apply with it needs a
  console. The script's own account must still see the VM folder of `[General] folder` and the
  VMs in it. Otherwise the dry run stops at the folder (since 0.11.6), and check 1 could not find
  the new VM and would fail the row (in place the script would
  read the replacement as gone and power the old VM on again, next to the replacement on the same
  addresses), and a VM of the new name which only OVF Tool's account sees is replaced without a
  question.
- Not yet run on a live system: any run with a limited account, override columns for the
  placement, `-NoPlacementDiscovery` and `-OvfToolPrompts`. The placement discovery and the VM
  folder have run live, with an account which holds every right.

### 6.2 Must use the same names: rename the existing VMs and deploy new ones

**The setup.** Monitoring, backup jobs and the inventory records name the VMs (`UAG3`), so the new
appliance must carry the old VM name. The old VM stays, under another name, as the rollback.

**What the script does.** `-Mode Cycle -InPlace -RenameOld` (section 9.8). Per row, in this order:
the export of the old appliance; the old VM renamed to `UAG3-old` through vCenter; its shutdown,
after a look in vCenter which stops the row first when a VM in the way holds the name `UAG3` (since
0.11.6: the rename is then taken back and the old appliance keeps serving); one more look in
vCenter right before the launch, to be sure the name is free; the new VM deployed as `UAG3`, on
the old addresses, in the folder the old VM stood in when the run made its plan (for an INI without
`target`, by the table of choice 3 above); the seven checks; with `-ImportAfterDeploy` the import
and the second verification; then into service. The old VM stays powered off as `UAG3-old`, in its
own folder.

| Fqdn | Name | IniFile | Enabled | Pair | NewName | VmName |
|---|---|---|---|---|---|---|
| `uag3-adm.example.test` | `UAG3` | `UAG3.ini` | `Y` | `A` | `UAG3` | |
| `uag4-adm.example.test` | `UAG4` | `UAG4.ini` | `Y` | `B` | `UAG4` | |

`NewName` holds the old name, or stays blank when the `name=` of the INI is the old name already.
`VmName` stays blank while the VM in vCenter is named like the row's `Name`. Two members of one
load-balanced pair carry two different `Pair` values (section 9.6).

```powershell
./UAG-Automated-Deploy.ps1 -Mode Cycle -InPlace -RenameOld -Workbook ./uags.xlsx `
    -Only UAG3,UAG4 -IniFolder ./ini -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `
    -PackageRelease 26.09 -VCenterCredential $vc -ImportAfterDeploy -RetireOld
```

The dry run says per row `[UAG3.ini] -RenameOld: the old VM 'UAG3' (vm-1234) is renamed to
'UAG3-old' after its export, before its shutdown; the name 'UAG3-old' is free, and the replacement
takes the name 'UAG3'`, and the `vCenter` table reads `after the rename of the old VM` under `Name
free`.

**By hand.** Nothing for the run itself. After the soak period the `-old` VMs are deleted in the
vSphere Client. While one is kept, its rollback is: power the new VM off, rename it (or delete it),
rename the old VM back from `UAG3-old` to `UAG3`, power it on (section 9.8).

**Watch for.**

- `-RenameOld` has not run on a live system yet. Try it on a sacrificial appliance first, with its
  rollback.
- It is refused before any work outside `-Mode Cycle -InPlace`, and together with
  `-AllowOverwrite`. In `Deploy` and the other modes the refusal reads `-RenameOld belongs to -Mode
  Cycle with -InPlace ...`, in a side-by-side cycle `-RenameOld needs -InPlace: ...`, and with the
  other switch `-RenameOld and -AllowOverwrite exclude each other: ...`.
- A suffixed name already taken stops the dry run (no row of it goes on): `-RenameOld: a VM
  named 'UAG3-old' exists in vCenter <host> (...), so the rename of the old VM 'UAG3' would fail and
  nothing would be deployed. Pass another -OldVmSuffix, or rename or remove this VM`. It happens at
  the next upgrade when the rollback VM of this one is still kept; a suffix naming the release of
  the VM being renamed (`-OldVmSuffix -2606`) avoids it.
- The old name becomes the name of the new VM, so it holds 32 characters at most, the limit of
  `uagdeploy.ps1`.
- A VM which holds the name of the new VM and is not the old VM of the row stops the dry run (a
  second VM under the old name stops it earlier, with `-InPlace: 2 VMs are named ...`, section
  13.4). Since 0.11.6 no line of a run with `-RenameOld` advises `-AllowOverwrite`, which is
  refused together with it: the line of the dry run ends `Rename or remove it in vCenter, or give
  the replacement another name (the NewName column, or name= of its INI).`, and at the apply the
  guard says `rename or remove it in vCenter; then -Resume`.
- A rename which fails stops its row before anything is shut down: the old appliance keeps serving.
  A deployment which fails puts the old VM back by itself: powered on, and renamed back when its name
  is free (section 9.8).
- The vCenter account needs the right to rename a VM (section 7.3).
- **Side by side and in `Deploy` the script does not rename.** The closest is the rename by hand,
  before the run: the old VM is renamed in the vSphere Client (`UAG3` to `UAG3-old`), `VmName` names
  it by its new name (its placement is read under it), and `NewName` gives the new VM the old name.
  A side-by-side cycle then passes: the new name differs from the name in `VmName`, and vCenter
  shows the old VM under `VmName` and no VM under the new name. Since 0.11.6 a step left out stops
  the dry run, with or without `-AllowOverwrite`: `VmName` left blank (`the replacement would take
  the VM name 'UAG3', the name of the VM it replaces ...`), or the rename not done yet in vCenter
  (the old VM, still running as `UAG3`, is refused as a VM which is not powered off, and the line
  says vCenter holds no VM named `UAG3-old`).
- **In `Deploy` on the old addresses** the old VM is also powered off by hand first, after
  `-Mode Export` (a `Deploy` exports nothing). The appliance is out of service from this power-off
  until the new one is in service, and a `Deploy` puts nothing back after a failure: the old VM
  stays off. The way back is by hand: power off or delete the new VM, or the half-made VM a failed
  OVF Tool may leave under the old name (the next dry run stops at it: `a VM named 'UAG3' exists
  ...`), then rename the old VM back and power it on. `-Mode Cycle -InPlace -RenameOld` does the
  same work with a way back of its own (not yet run on a live system, above): it shuts the old VM
  down only after its export, and after a failed deployment powers it on and renames it back by
  itself.

### 6.3 Must use new names: keep the existing VMs and deploy new ones

**The setup.** Each new appliance gets a VM name of its own (`UAG1-2609`), and each old VM keeps its
name.

**What the script does.** This is the default of every mode. `NewName` names the new VM, and the INI
stays as it is (section 4.1). Where the INI says nothing about the placement, the new VM goes where
the old one is: the same datacenter, cluster, datastore, port groups and VM folder (section 11.1).
The mode decides the rest:

| Mode | The old VM | The addresses of the new appliance |
|---|---|---|
| `-Mode Deploy` | Untouched. | Its own, free ones. |
| `-Mode Cycle`, side by side | Keeps running, quiesced after the cut-over. | Its own, already members of the load balancer's pool. |
| `-Mode Cycle -InPlace` | Shut down after its export, kept powered off as the rollback. | The old ones. |

| Fqdn | Name | IniFile | Enabled | Pair | NewName | VmName |
|---|---|---|---|---|---|---|
| `uag1-adm.example.test` | `UAG1` | `UAG1.ini` | `Y` | `A` | `UAG1-2609` | |
| `uag2-adm.example.test` | `UAG2` | `UAG2.ini` | `Y` | `B` | `UAG2-2609` | |

In place, for example:

```powershell
./UAG-Automated-Deploy.ps1 -Mode Cycle -InPlace -Workbook ./uags.xlsx -IniFolder ./ini `
    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 -PackageRelease 26.09 `
    -VCenterCredential $vc -ImportAfterDeploy -RetireOld
```

Side by side the same command without `-InPlace`, with INIs (or override columns) giving the new
appliances their own addresses. In every mode the `vCenter` table of the dry run reads `yes` under
`Name free` for each new name.

**By hand.** Side by side: the new addresses join the load balancer's pool once, before the run
(section 9.1). After the soak period: the old VMs are deleted in the vSphere Client. The retirement
checklist of `-RetireOld` lists the steps.

**Watch for.**

- A new name carried by a VM in the folder the new VM goes to stops the dry run with the text of
  "One rule on names" above. Another name is the remedy. `-AllowOverwrite` is only for a VM which
  may be deleted: by its options OVF Tool powers off and deletes the VM of the name when it sits in
  the folder the new VM goes into (not yet seen on a live system). Since 0.11.7 a VM of the name in
  another folder is a note (`yes (N elsewhere)`), stays, and is read again after the child; check
  1 tells the new VM apart from it by its vCenter id (not yet proven in the lab). In a cycle (since
  0.11.6) the switch covers only a VM which is powered off (in place also the row's own old VM),
  never the old VM of another row, and in every cycle a `NewName` equal to the `VmName` (else the
  `Name`) of another enabled row stops the dry run.
- `NewName` holds 32 characters at most: letters, digits, `.`, `-`, `_` and spaces.
- At the next upgrade the VM deployed now is the old one: `NewName` and `VmName` move on together
  (section 4.3).
- On a live system: in place with new names, many times (in blocks on Windows
  too), the names taken from the INI's `name=` (the `NewName` column and the reading
  of the old VM's folder came later); `Deploy` with `NewName` and the folder of the old VM:
  yes. A cycle with `NewName` and the folder of the old VM, and side by side with its
  cut-over by quiesce: not yet.

### 6.4 Must keep the VM names, move them to an "old" folder, and deploy with new VM names

**The setup.** The old VMs keep their names, but leave the folder of the running fleet for a folder
of retired VMs, for example `UAG/Old`. The new VMs, under new names, take the place of the old ones.

**What the script does.** Everything of 6.3: new names in `NewName`, and the folder of each new VM
read from its old VM. The move is the one part the script does not do, since it never moves a VM.
When the move happens decides where the new VM lands:

| The old VM is moved | The new VM lands in | What to set |
|---|---|---|
| After the run (recommended) | The folder the old VM stood in during the run: the place of the fleet. | Nothing more. |
| Before the run | The "old" folder: it follows its old VM there. | A column `[General] folder` naming the folder of the fleet (`UAG/Prod`), so the new VM goes there instead. |
| Between the dry run and the apply | The folder the old VM stands in when the apply makes its plan: the apply reads the placement again. | Read the `Prepared INI` block of the apply before typing the phrase. |

The order of work, the recommended way:

1. The "old" folder is created in the vSphere Client: the script creates none.
2. The run of 6.3.
3. After the run has ended, each old VM is moved into the "old" folder by hand. In place the old VM
   is powered off by then; side by side it still runs, quiesced.
4. After the soak period, the old VMs are deleted.

**Watch for.**

- Move an old VM only after its run has ended. In place the script follows the old VM by its
  vCenter id during the run, and a move in the middle of a run has not been tried.
- Since 0.11.7 the name is checked in the folder the new VM goes to: a VM kept in the "old"
  folder under a later `NewName` is named in a note (`yes (1 elsewhere)`) and stays (not yet proven
  in the lab). The "old" folder belongs beside the folder of the fleet, never inside it ("One rule
  on names" above).
- In place, an old VM must be the one VM of its name. Two VMs of one name, one of them kept in the
  "old" folder from an earlier cycle, stop the dry run: `-InPlace: 2 VMs are named '<name>' in
  vCenter <host> (...); the script does not choose between them. Where they sit: <id> (<state>) in
  the folder '<path>' of datacenter '<dc>'; ... The one powered off may be the rollback of an
  earlier cycle of this row: delete or rename it in vCenter once it is no longer needed, and the
  next run finds the VM of the appliance under its name`.
- A folder written in a column is checked against vCenter in the dry run since 0.11.6 (choice 3
  above): a path vCenter does not hold stops the dry run before anything is shut down. Before, OVF
  Tool met it at the deployment, in place after the old appliance was shut down. The check has not
  run in a lab yet.
- On a live system: the folder of the old VM read and used for the new VM in `Deploy`:
  yes. In a cycle, and with a column `[General] folder`: not yet.

### 6.5 Must rename the VMs, move them to an "old" folder, and deploy with the same names in the same place

**The setup.** The new VMs carry the old names (as in 6.2) and stand where the old ones stood. The
old VMs, renamed, go to a folder of retired VMs.

**What the script does.** `-Mode Cycle -InPlace -RenameOld`, as in 6.2, with the same rows and the
same command. For an INI without `target`, the folder of each new VM is read in the plan, before
anything is renamed, so the new VM lands in the folder of its old VM. The move to the "old" folder
is by hand, after the run.

The order of work:

1. The "old" folder is created in the vSphere Client.
2. The run of 6.2.
3. After the run has ended, each `-old` VM, powered off by then, is moved into the "old" folder.
4. After the soak period, the `-old` VMs are deleted.

**The same by hand before the run,** and the one way side by side or in `Deploy`: each old VM is
renamed and moved in the vSphere Client first. Then `VmName` names the old VM by its new name
(`UAG3-old`), `NewName` holds the old name (`UAG3`), and a column `[General] folder` names the folder
of the fleet; without the column the new VM would follow its old VM into the "old" folder. In
`Deploy` on the old addresses the old VM is also powered off by hand first, after `-Mode Export`,
with the outage and the way back by hand of section 6.2. A side-by-side cycle passes only when the
rename is done and `VmName` holds the new name of the old VM; otherwise the dry run stops (6.2).

| Fqdn | Name | IniFile | Enabled | NewName | VmName | `[General] folder` |
|---|---|---|---|---|---|---|
| `uag3-adm.example.test` | `UAG3` | `UAG3.ini` | `Y` | `UAG3` | `UAG3-old` | `UAG/Prod` |

**Watch for.** Everything of 6.2 and 6.4. `-RenameOld` has not run on a live system yet. The
rollback of section 9.8 holds wherever the old VM stands; moving it back to its old folder is the
administrator's choice.

### 6.6 Must keep the VM names and leave them where they are, and deploy with new VM names to a "new" folder

**The setup.** The old VMs stay where they are, under their names. The new VMs, under new names, go
into another folder, for example `UAG/2609`.

**What the script does.** `NewName` gives the new names, and a column headed `[General] folder`
names the new folder for each row (section 4.4). The rest of the placement (the target, the
datastore, the port groups) is still copied from the old VM when the INI lacks it; only the folder
comes from the column, and no folder is read from vCenter. This works in every mode.

| Fqdn | Name | IniFile | Enabled | NewName | `[General] folder` |
|---|---|---|---|---|---|
| `uag1-adm.example.test` | `UAG1` | `UAG1.ini` | `Y` | `UAG1-2609` | `UAG/2609` |
| `uag2-adm.example.test` | `UAG2` | `UAG2.ini` | `Y` | `UAG2-2609` | `UAG/2609` |

The order of work:

1. The "new" folder is created in the vSphere Client: the script creates none.
2. The column is added to the `UAGs` sheet and filled for the rows to place there; a blank cell
   changes nothing.
3. The dry run: its `Prepared INI` block names the folder and says it comes from the workbook column,
   and since 0.11.6 one line under the `vCenter` table says the folder exists (`VM folder:
   'UAG/2609' ([General] folder) exists in datacenter '<dc>' of vCenter <host> (rows UAG1, UAG2)`).
   A folder vCenter does not hold stops the dry run here.
4. The apply.

Instead of the column: `folder=` in the INI (one INI per folder), or, on a console and for an INI
without `target`, an `n` at the placement question and the folder chosen from the numbered list.
The list shows only folders which exist, but its answer is kept for this run only, and the lists
have not run on a live system yet.

**Watch for.**

- The folder is a path under the datacenter of the target. A folder in another datacenter needs a
  target for this datacenter too (a column `[General] target`, as in 6.1).
- Since 0.11.6 the dry run checks the folder (choice 3 above): a path vCenter does not hold, or
  one the vCenter account cannot see, stops it with the folder, the datacenter and the vCenter
  named. The check reads; whether the account may create a VM in the folder shows only when OVF
  Tool runs, so one `Deploy` of a single new appliance, which replaces nothing, still proves the
  rights first with nothing shut down. Before 0.11.6 a wrong path reached OVF Tool, in place after
  the old appliance was shut down.
- How OVF Tool reads a folder name holding a `/` or a blank is not known yet.
- On a live system: `NewName` and a `[General] folder` handed to OVF Tool: yes (the
  folder came from the placement discovery). A column `[General] folder`: not yet.

### 6.7 Must rename the VMs and leave them where they are, and deploy with the original names to a "new" folder

**The setup.** The old VMs stay in their folder under new names. The new VMs take the original
names, in another folder.

**What the script does.** `-Mode Cycle -InPlace -RenameOld` (6.2) with a column `[General] folder`
naming the new folder (6.6). The old VM becomes `<its name>-old` and stays powered off where it is;
the new VM takes the original name, on the old addresses, in the new folder. Since 0.11.7 the
rename is no longer needed for this: without `-RenameOld` the old VM keeps its name in its own
folder (below, "Both VMs under the original name").

| Fqdn | Name | IniFile | Enabled | Pair | NewName | `[General] folder` |
|---|---|---|---|---|---|---|
| `uag3-adm.example.test` | `UAG3` | `UAG3.ini` | `Y` | `A` | `UAG3` | `UAG/2609` |

The command is the one of 6.2, with `-Only` naming the rows of this table (here `-Only UAG3`),
each row with its folder cell. The order of work: the "new" folder created in the vSphere Client
first, then the dry run (it shows the `-RenameOld` line, `after the rename of the old VM` under `Name
free`, and the folder from the column), then the apply. After the soak period the `-old` VMs are
deleted.

Side by side or in `Deploy`: the rename by hand before the run, `VmName` naming the renamed VM
(`UAG3-old`), `NewName` the original name, and the column for the folder. In `Deploy` on the old
addresses the old VM is also powered off by hand first, with the outage and the way back by hand
of section 6.2.

**Both VMs under the original name, one in each folder (since 0.11.7).** vCenter
allows it, and since 0.11.7 the script does too, in place: the same row and the same command
without `-RenameOld`, and the old VM stays powered off under its own name in its own folder as the
rollback. The dry run says so, under `yes (1 elsewhere)` in the `Name free` column:

```text
  [UAG3.ini] -InPlace under the same VM name 'UAG3': the old VM (vm-3) sits in the folder 'UAG'
  of datacenter 'DC1', outside the folder the replacement goes to (the folder 'UAG/2609' of
  datacenter 'DC1'), so it is neither renamed nor deleted (OVF Tool replaces a VM of the name in
  the folder of the new VM only: not yet proven in the lab): it stays powered off as the rollback
  under its own name. Once the replacement is in service two VMs carry the name 'UAG3'; delete or
  rename the old one after the soak period, before the next cycle of this row.
```

With `-AllowOverwrite` one line more says OVF Tool does not delete the old VM. During the run the
guard before the launch confirms the name is free in the new folder, the old VM is read by its id
after the child (the step `untouched`), check 1 picks the new VM by its id (`new since the
launch`), and the retirement checklist and the startup notice name both VMs by their ids and
folders. The next in-place cycle of the row stops at the two VMs of one name, with where each sits,
until the old one is deleted or renamed after the soak period. `-Mode Verify` with the column
`[General] folder` in the workbook tells the two apart by this folder. Side by side the original
name is still refused (choice 2 above): the old VM serves until the cut-over.

Not yet proven in the lab: OVF Tool leaving the old VM alone in its folder ("One rule on names").
The lab tests of this reading and of such a cycle come first; until they have passed, `-RenameOld` is the
way for an appliance whose old VM must not be lost.

**Watch for.** Everything of 6.2 and 6.6. `-RenameOld`, the column `[General] folder` and the two
VMs of one name have not run on a live system yet.

### 6.8 Other scenarios

Short recipes, each with the section holding the detail:

- **One INI for several new appliances.** One template INI named by several rows, each row with its
  own `NewName` and override columns for its addresses and names; `-Mode Deploy` (section 4.4). Not
  yet run on a live system.
- **A new appliance made like a running sibling.** `IniFile` blank and `CloneFrom` naming the
  sibling's row, after `-Mode Export -SaveBaseline`; `-Mode Deploy` (section 4.5). Not yet run on a
  live system: no appliance has booted from the INI of an export yet.
- **An upgrade with no hand-made INI.** `IniFile` blank: the row deploys from the baseline of its
  own appliance (section 4.5). Not yet run on a live system.
- **The pool and DNS cannot change.** In place: `-Mode Cycle -InPlace` (section 9.2). Run on a live
  system many times.
- **The pool can take new members.** Side by side: the replacements on their own addresses, the
  traffic moved by quiesce (sections 9.1 and 9.4). With `-ManualCutover` the script leaves both
  quiesce states alone, and the network team moves the pool. Not yet run on a live system.
- **A network of its own for the new appliances.** A column `[General] netInternet` (or
  `netManagementNetwork`, `netBackendNetwork`) names the port group; the rest of the placement is
  still copied from the old VM. Another datastore: a column `[General] ds`. Another cluster: a
  column `[General] target`, and with it `[General] folder` (6.1). Override columns have not run on
  a live system yet.
- **One, two or three network adapters.** The `deploymentOption` of the INI decides. Only the
  adapters it has are filled from the old VM, so a third adapter of the old VM never lands in a
  two-NIC INI (section 11.1). The `Fqdn` names the management interface: `ip1` with two or three
  adapters, `ip0` with one.
- **New appliances which start quiesced** (`quiesceMode=true` in the INI). In `-Mode Deploy`,
  `-IntoService` puts each one into service after its checks; `-StayQuiesced` leaves them out of
  service; with neither, an apply on a console asks once (Step 3 of section 5). An INI without
  `quiesceMode=true` starts its appliance in service, with `-StayQuiesced` too; since 0.11.6 the
  plan names such rows. A cycle ignores both switches: it puts its new appliances into service by
  itself (side by side, `-ManualCutover` leaves both quiesce states alone), and since 0.11.6 its dry
  run warns about each row whose new appliance would start in service. `-IntoService` has run
  live; `-StayQuiesced` has not.
- **Keep the configuration of the old appliance.** `-ImportAfterDeploy` in a cycle (section 9.5),
  run live many times; `-Mode Import` for a saved configuration, with a backup first (Step 4 of
  section 5, section 10).
- **Several vCenter Servers.** One credential each, `-VCenterCredentialByHost` (section 7.4). Not
  yet run on a live system.
- **vCenter 6.5 to 6.7.** Nothing to set: the script finds the older API by itself (section 7.2).
  Not yet run on a live system.
- **A standalone ESXi host, no vCenter.** Every vSphere key written into the INI, and
  `-NoVCenterCheck` (section 7.2). No name is looked up then, so OVF Tool replaces a VM of the same
  name on the host without a question: check the name by hand first. A cycle still refuses a new
  VM named like a VM the workbook names: the old VM of any row with a `Name`, enabled or not
  (`VmName`, else `Name`), and, for a row outside the run, the VM of its own deployment (a filled
  `NewName`, else the `name=` of its INI). No VM folder is checked.
  `-InPlace` and `-RenameOld` need a vCenter. Not yet run on a live system.
- **Admin SAML on.** `AuthMode SAML` for the row, the `Fqdn` a name the identity provider knows,
  and somebody at the console for each browser sign-in (Steps 3 and 5 of section 5, section 7.5).
  Run live.
- **A large fleet in blocks, on Windows.** `Pair` names the blocks; `-ThrottleLimit 2
  -AllowChildPrompts` runs the children of a block in windows of their own (section 9.6). Run
  live. On macOS and Linux the children run one after the other in this console.
- **A backup only.** `-Mode Export`, which reads only (Step 1 of section 5). Run live.
- **A health check only.** `-Mode Verify` (Step 2 of section 5); `-InService` for a fleet in service;
  `-ExpectRelease 26.09.1` after a patch release (section 12). `-Mode Verify` ran live;
  `-InService` not yet.
- **Upgrades one after the other.** `-OldVmSuffix` with the release in it (`-2606`), so the
  rollback VM of the last cycle does not stop this one (6.2); `NewName` and `VmName` move on by one
  release (section 4.3).
- **The same name, and the old VM may go.** `-Mode Cycle -InPlace -AllowOverwrite`, the new VM in
  the folder of the old one: OVF Tool deletes the old VM after the export and the shutdown, and
  the rollback is the export, deployed with the previous OVA (section 9.2). Side by side the dry
  run refuses it (choice 2 above). In `Deploy`, `-AllowOverwrite` lets OVF Tool power off the VM
  of the name in the folder of the new VM and delete it when it deploys: with no quiesce, no drain
  and no export first, and nothing powers anything on again after a failure. A running appliance
  under the name is out of service from then on. So in `Deploy` the switch is only for a VM which
  may go, and `-Mode Export` runs first. One guard stays, and only for an INI on the old
  addresses: while the old appliance still answers there, the dry run stops (`... Power the old
  appliance off first, or pass -AllowAddressInUse.`); with addresses of its own nothing stops the
  replacement. Not yet run on a live system; `-RenameOld` (6.2) keeps a rollback VM instead.
- **Mark the old VMs, and give the new ones names of their own.** `-RenameOld` with a `NewName` of
  its own: the old VM becomes `<its name>-old`, the new one carries its new name (section 9.8). Not
  yet run on a live system.

## 7. Authentication, credentials and secrets

- `JWT` (default) and `Basic` use the UAG local admin credential, asked for once per run (`-Credential`
  or `-SecretName` for unattended runs). JWT sends the password once and uses a short-lived token
  afterwards; Basic sends it on every request. A cycle asks for it only when it is needed: when a
  selected row with `AuthMode JWT` or `Basic` still has a step on its OLD appliance (its export, the
  quiesce of the cut-over, the quiesce of `-DrainSeconds`, or the un-quiesce of an appliance this
  run quiesced). A cycle whose rows all use `AuthMode SAML` asks for none (since 0.10.3; earlier
  versions asked and never used the answer). The new appliances are signed in to with the admin
  password the deploy sets.
- `SAML` rows open a browser (`-Browser`, or the first found) on the appliance's admin login; the
  administrator signs in at the identity provider; the script takes the session cookies and the
  XSRF token from the browser and closes the sign-in. By default every sign-in opens a browser of
  its own, on a new and empty profile, and closes it right after: every sign-in asks for the
  password and the second factor. With `-SharedBrowserProfile` every sign-in of a run uses one
  browser window, on a profile made for the run: the first sign-in takes the password and the
  second factor, and the later ones use the session the identity provider already gave (0.10.4 made
  this the default; since 0.10.5 it is a choice). Section 7.5 has the whole of it: what the
  administrator sees, the kinds of profile, the choice of the browser, the bell and the question
  after a sign-in nobody finished. One login per `IdpGroup` before any work in `Export`, `Verify`
  and `Import`; in a cycle, at the start of each block, right before its exports (Step 5). In
  practice an appliance refuses the cookies of another one, so each appliance gets a sign-in of its
  own. Under `-SkipCertificateCheck` the cookies of one appliance are never tried on another: any
  host answering at the next name would receive them, so each appliance gets its own browser login,
  and a note says so per group. The browser takes commands on a local port of this machine for as
  long as it is open: by default only while a sign-in is in progress; with one browser for the run,
  for the whole run, and the machine is then one nobody else uses at the time (section 15.9). A
  login which fails (the appliance unreachable, no browser found, a `no` or no answer at the
  question of section 7.5) fails its row only; the rest of the fleet goes on. A session the
  appliance drops mid-run is opened again in this process only, so fleets with SAML rows run
  `Export` and `Verify` with `-ThrottleLimit 1`; a cycle runs its exports in this process anyway
  and opens the sign-in again when a session has expired. The cookies the script takes live in
  memory, masked in every log, never written; the browser keeps its own in its profile folder,
  which is deleted after the sign-in or, with one browser for the run, at the end of the run (a
  folder kept with `-BrowserProfileDir` is the exception, section 15.9).
- `Deploy` and `Cycle` ask once for the root and admin passwords of the new appliances, once per UEM
  section kind for the UEM console password (`-UemPassword`), and once for the vCenter credential (it
  serves the placement discovery, the VM-name lookup, the power actions and the rename in place, the
  launch copy and check 1; when a row lacks a vSphere key it is asked for early, before the dry run's
  checks, because the placement is read with it). Before the first login to each vCenter the run
  prints the host and the user name (`vCenter login: <host:port> (user '<user>')`). A run whose INIs
  name several vCenter Servers never sends one credential to all of them unasked: each server gets
  its own answer or its own entry in `-VCenterCredentialByHost` (section 7.4). The passwords reach the child through environment
  variables of the child process and a launch copy of the INI: the vCenter password sits inside the
  copy's `target=` while the child runs, and the copy is deleted when the child ends (section 15.1).
  Never this script's command line, never the administrator's INI, never a transcript, a log, a state
  file or a window title. The child's command line holds no value of the run either: the transcript
  path and the window title travel as environment variables too. When the children of a block run in
  separate windows, one launch copy exists per running child (up to `-ThrottleLimit`), each deleted
  the moment its child ends.
- `uagdeploy.ps1` itself places `--prop:rootPassword` and `--prop:adminPassword` on OVF Tool's command
  line and the vCenter password in the `vi://` locator while OVF Tool runs. The script does not change
  the package; it documents this. `-OvfToolPrompts` lets OVF Tool ask for the vCenter password in the
  console instead, and so no launch copy holds it. The serial child's console lines pass through the
  same masking as the transcript, so a secret a package echoes reads `********`.
- The prepared INI the script writes into the run folder (section 11.1) holds no secret: a built
  `target` carries the user name and never a password, and an INI which itself holds a password is
  never copied there.
- Passwords, tokens, cookies and the Basic header are masked in the console, the logs, the state files
  and the results. The appliance masks stored secrets as `*****` in every export; the script keeps them
  masked, and a read-back difference on a secret key shows both sides masked. The INI check of the dry
  run names a line and its key, never its value. `-Redact` replaces the value of every known secret
  key with `[REDACTED]` in the exported JSON, INI and side files; such files cannot be imported.

### 7.1 The vCenter certificate: not verified by default

Every connection to vCenter is encrypted. A certificate check adds proof of who answers: the machine
at the vCenter name shows a certificate, and the deploying machine accepts it only when it trusts
the authority which signed it. Most vCenter Servers present a certificate signed by their own
built-in authority, which a workstation does not trust unless someone installed its root certificate
there. With the check on, the script's calls fail on such a vCenter, and OVF Tool stops at a
question about the certificate's fingerprint.

Since 0.10.0 the check is **off by default** for both parties talking to vCenter:

- The script's own calls (the VM-name lookup, the placement discovery, the shutdown and power-on in
  place, the rename, check 1) accept any certificate.
- Omnissa's `uagdeploy.ps1` is started with `-noSSLVerify`, a switch the stock script declares itself
  and hands on to OVF Tool, so OVF Tool accepts any certificate too. Nothing else of the package is
  touched.

Every `Deploy` and `Cycle` run says so in one line, and `Verify` says it when check 1 calls vCenter:

```text
  [note] vCenter certificate not verified (the default): the script's vCenter
  calls and OVF Tool accept any certificate. -VerifyVCenterCertificate
  verifies both.
```

**What the default means for the vCenter password.** The vCenter user name and password go to
whichever machine answers under the vCenter name. On the organization's own management network this
is the vCenter Server. On a network where another machine could answer in its place (an untrusted
segment, a tampered DNS entry) the credential would reach the impostor. So:

- The default suits a trusted management network, which is where an appliance deployment normally
  runs.
- `-VerifyVCenterCertificate` is the choice wherever this is in doubt, and wherever the
  organization's policy asks for verified certificates. The script's calls then accept a trusted
  certificate only, and `uagdeploy.ps1` is started without `-noSSLVerify`, so OVF Tool checks the
  certificate too. The deploying machine must trust the certificate first: the vSphere team provides
  the root certificate of vCenter's certificate authority, and it is installed in the trust store of
  the operating system. Whether OVF Tool then accepts the certificate without a fingerprint question
  has not been proven in the lab yet. So with the switch the plan lists `OVF Tool may ask to accept
  the vCenter certificate fingerprint` among the prompts of every child (0.10.1), and the children
  stay in this console, where such a question can be answered, unless `-AllowChildPrompts` puts them
  in their windows. With no console nobody can answer it, and the dry run warns:
  `[warn] -VerifyVCenterCertificate with no console: OVF Tool's fingerprint question cannot be answered; ...`
  When the certificate is not trusted on this machine the child then stops before the VM is
  created (in place the old VM is then powered on again).

Three details:

- `-noSSLVerify` is passed only when the `uagdeploy.ps1` in use declares the parameter (the 26.09
  script does). With an older package a note says so (`the uagdeploy.ps1 in use declares no
  -noSSLVerify parameter ..., so the switch is not passed`), the certificate note speaks of the
  script's own calls only, and OVF Tool may ask about the fingerprint inside the child.
- `-SkipCertificateCheck` is a separate matter: it covers the calls to the appliances (a fresh
  appliance presents a self-signed admin certificate). It no longer touches the vCenter calls.
- The fingerprint prompt is predicted for every row with a `vi://` target under
  `-VerifyVCenterCertificate`, with or without `-NoVCenterCheck`. Once the lab has shown OVF Tool
  accepting a trusted certificate without the question, a later version can drop the prediction.

### 7.2 vCenter releases: two generations of its API

The script talks to vCenter through its REST API. vCenter 7 and 8 answer under `/api`. vCenter 6.5
to 6.7 carry an older form of the same API under `/rest`. Nothing has to
be set: the script tries the newer login first and turns to the older one only when vCenter answers
"not found" (HTTP 404) there; the generation found is used for the rest of the run. A run on the
older API says so once per vCenter: `[note] vCenter <host>: the older API under /rest is in use
(vSphere 6.5 to 6.7; /api/session answered 404). ...`. No such note means vCenter answered under
`/api`. A refused login,
a wrong password above all, is final and is never sent a second time, since every failed login
counts against the account.

Before the first login the run names the vCenter Servers of its INIs (the hosts in `target`, and
`-VCenter`), each with the user name going there. One server prints the first form, several print
the second:

```text
  vCenter login: vc.example.test:443 (user 'svc-uagdeploy@vsphere.local')
  vCenter logins: vc-a.example:443 (user 'svc-uag-a@vsphere.local'),
  vc-b.example:443 (user 'svc-uag-b@vsphere.local')
```

The line comes right before the login itself. A host which is not one of the organization's vCenter
Servers (a typing error in an INI) shows here: correct the INI. Since 0.10.2 such a host receives a
credential only when the administrator said so for this very host (section 7.4).

The paths of the older API are taken from Chad Ingram's UAG-Replace script and have not been run on a
vCenter of this generation yet. An administrator with a vCenter 6.5 to 6.7
starts with a dry run (it only reads from vCenter) and compares what it prints with the vSphere
Client before the first `-Apply`. A guest shutdown such a vCenter does not offer is handled like a
refused one (section 9.9).

An ESXi host on its own has no vCenter API at all. When `target` names a host, pass
`-NoVCenterCheck`: no lookup, no check 1, no placement discovery; `-InPlace` and `-RenameOld` need a
vCenter.

### 7.3 What the vCenter account needs

| For | The right, in plain words | In the vSphere Client's list of privileges |
|---|---|---|
| Every `Deploy` and `Cycle`, check 1 of `Verify` | Seeing the inventory: the VMs, and for the placement discovery the datacenters, clusters, ESXi hosts, datastores, networks and, since 0.11.3, the VM folders. An object the account cannot see is simply not found. A VM folder the account cannot see reads `VM folder  : not read`, and the deployment goes on without it. An account which may not see the folders above the old VM's own folder can also make the script read the VM as sitting at the top level of the datacenter (read in the code, not tried in a lab). Section 6.1 says how such an account names the folder itself. Since 0.11.6 a folder named in an INI or a column which the account cannot see stops the dry run, as a folder vCenter does not hold (section 6, choice 3). | Read access (the Read-only role or better) on the part of the inventory the appliances live in |
| Every `Deploy` and `Cycle` | Deploying an OVF: creating the new VM in the VM folder of `[General] folder` (without one, at the top level of the datacenter), on the cluster or host of `target`, on the datastore of `ds` and with the port groups of the network keys, then powering it on (`uagdeploy.ps1` starts OVF Tool with `--powerOn`). This is OVF Tool's need, not the script's; OVF Tool logs in with the same account. | The role the vSphere team uses for OVF deployments, with the right to power a VM on |
| A VM of the new name replaced by OVF Tool, in the VM folder the new VM goes to (since 0.11.7; a VM of the name in another folder is left alone, not yet proven in the lab): with `-AllowOverwrite`, with `-NoVCenterCheck`, or on a cycle resume for the half-made VM of a failed attempt (since 0.11.6 in a cycle, with `-AllowOverwrite` only a VM which is powered off, in place also the old VM of the row itself, and never the old VM of another row; the half-made VM only when the run folder shows a launch for the row) | Powering this VM off and deleting it (`uagdeploy.ps1` starts OVF Tool with `--powerOffTarget --overwrite`). | The rights to power off and to remove a VM, in the same role |
| `-InPlace` | Shutting the old VM down through its guest, powering it off, and powering it on again for a restore. | `Virtual machine > Interaction > Power off` and `Power on` |
| `-RenameOld` | Renaming the old VM, and renaming it back in a restore. | The `Rename` privilege of virtual machines. The vSphere 8 list shows it under `Virtual machine > Change Configuration`; the script's own messages call it `Virtual machine > Edit inventory > Rename`. Both mean the right to rename a VM. |

The dry run exercises the reading rights only. The power and rename rights are first used at
`-Apply`: a refused rename stops its row before anything is shut down, and a refused shutdown leaves
the old appliance running, so a missing right of the script is found before any downtime. The
rights of OVF Tool are first used by the child. In place this is after the old appliance is shut
down, and a refusal then powers the old VM on again (Step 5). One `Deploy` of a single new
appliance, which replaces nothing, finds such a gap with nothing shut down (section 6.1).

### 7.4 Several vCenter Servers: one credential each (`-VCenterCredentialByHost`)

Most fleets live in one vCenter Server. Nothing in this section applies to them: one credential, one
prompt, as before.

Some fleets span two or more vCenter Servers, two sites for example. Each INI names its vCenter in
`target=`. Up to 0.10.1 the one vCenter credential of a run went to every vCenter any INI named, so a
typing error in one INI, or a host name somebody put there on purpose, would have received the
password. Since 0.10.2 a credential goes to a second vCenter only after the administrator said yes
for this very server.

**On a console.** The script lists the servers and asks once per server, before it logs in anywhere:

```text
  This run names 2 vCenter servers without a credential of their own
  (vc-a.example, vc-b.example): each is asked for before a login to it.
  vCenter vc-a.example: use the credential of 'svc-uag@vsphere.local' here?
  (yes/no): yes
  vCenter vc-b.example: use the credential of 'svc-uag@vsphere.local' here?
  (yes/no): no
  vCenter vc-b.example (the credential of this vCenter Server alone, for
  this run)
  User name: svc-uag-b@vsphere.local
  Password for user svc-uag-b@vsphere.local: ********
```

- `yes`, the whole word: the credential shown is used at this server.
- `no`: the script asks for a user name and a password for this server alone.
- No credential given yet: the script asks for the first server's credential, then offers it for
  each other server in the same way.

**With no console** (a scheduler, a pipeline), or with `-NoGuide`, nobody can answer. The run stops
before any login, and a dry run stops the same way:

```text
ERROR: 2 vCenter servers (vc-a.example, vc-b.example) would receive the one
credential of 'svc-uag@vsphere.local'. Name each in -VCenterCredentialByHost
@{ 'vc-a.example' = $cred; ... } (the same credential may be given for
several), or run on a console to be asked per server. Nothing was sent to any
vCenter.
```

Such a run names each server in a table, one entry per server:

```powershell
$a = Get-Credential -Message 'vCenter A'   # svc-uag-a@vsphere.local
$b = Get-Credential -Message 'vCenter B'   # svc-uag-b@vsphere.local
./UAG-Automated-Deploy.ps1 -Mode Cycle -InPlace -Workbook ./uags.xlsx `
    -IniFolder ./ini -UagDeployScript ./uagdeploy/uagdeploy.ps1 `
    -VCenterCredentialByHost @{ 'vc-a.example' = $a; 'vc-b.example' = $b }
```

In a scheduled run the two credentials come from the organization's vault, not from
`Get-Credential`. The rules of the table:

- A key is a host name, which then covers every port, or `host:port`. Letter case does not matter.
- A value is a credential. The same credential may be given for several servers: naming a server in
  the table is the administrator's yes for it.
- A server the table does not name takes `-VCenterCredential`, or the credential typed at the prompt.
  One server left to it is fine. Two or more bring the questions back, or the stop with no console.
- A key holding a user name, a scheme such as `https://` or a path is refused, and the message does
  not repeat it, since a password may sit in such a value.
- The table is written nowhere: not in the manifest, not in the printed command line of the guided
  run. It is given again on a `-Resume`, where the same rule applies.
- A key naming none of the servers of the selected rows gets a note. It is usually a typing error,
  and it would leave the real server to the other credential.

Each credential serves its own server only: the script's logins there (the placement discovery, the
VM-name lookup, the shutdown, the power-on and the rename in place, check 1) and the vCenter password
of the launch copy for the children deploying to it. `-NoVCenterCheck` does not lift the rule, since
the launch copy still carries a password; with `-NoVCenterCheck` and `-OvfToolPrompts` together the
script sends nothing to vCenter, and nothing is asked.

**One more check: the user inside `target=`.** The launch copy keeps the user name the INI's
`target=` holds and takes only the password from the credential. When the two name different
accounts, OVF Tool would log in as the user of the target with the other account's password, and
vCenter counts a failed login. The dry run warns:

```text
  [uag3.ini] the INI's target names the user 'svc-old@vsphere.local' for
  vCenter vc-a.example, and the credential of this run for it is of
  'svc-uag-a@vsphere.local': the launch copy keeps the user of the target and
  takes only the password, so OVF Tool would log in as 'svc-old@vsphere.local'
  with the password of 'svc-uag-a@vsphere.local'. ...
```

Make the two agree: the user in `target=`, or the credential. Two spellings of one account, `DOMAIN\user` and
`user@domain`, bring the warning as well; nothing has to change then.

### 7.5 The sign-in browser

A row with `AuthMode SAML` is signed in to through a browser. An appliance whose admin SAML is on
has no password sign-in the script could use, so a person signs in at the identity provider and the
script takes the session from the browser.

There are two ways to run these sign-ins:

- **By default, every sign-in gets a browser of its own.** It opens, the administrator signs in,
  and it closes. Every sign-in asks for the password and the second factor.
- **With `-SharedBrowserProfile`, one browser takes every sign-in of the run.** The first sign-in
  asks for the password and the second factor; the later ones pass by themselves.

0.10.4 made the one browser the default. Since 0.10.5 it is a choice, for the reason given below
under "Why one browser for the run is a choice".

**In plain words.** Think of a visitor's badge. By default the administrator goes back to the front
desk for a new badge at every door: each appliance opens a new, empty browser, and the identity
provider asks for the password and the second factor every time, four times for four appliances.
With `-SharedBrowserProfile` the badge is kept for the visit. The first sign-in shows the password
and the second factor. The browser stays open, so the identity provider knows it at the next door
and lets it through. When the run ends the badge is handed back: the script closes the browser and
deletes everything the browser kept.

**The administrator's own browser is never touched.** In both ways the script starts a browser of
its own, on a profile of its own. A profile is the folder in which a browser keeps its cookies and
settings. The Chrome or Edge the administrator works in every day is a separate program with a
separate profile. The script never looks into it, never closes one of its windows or tabs, and
never signs anything in or out there. Windows open in it, on vCenter or anywhere else, stay exactly
as they are during a run. And nothing of it is in the browser of the script: no bookmark, no saved
password, no open session.

**What the administrator sees by default.**

1. Right before a sign-in the console rings its bell and says `Opening browser for SAML
   authentication...`.
2. A new browser window opens on the sign-in of one appliance. Its profile is new and empty, made
   for this one sign-in.
3. The administrator signs in at the identity provider, with the password and the second factor.
4. The script sees the Admin UI appear (`Admin page detected. ...`), takes the session (`Session
   cookie auth confirmed ...`) and closes this browser. Its profile folder is deleted.
5. The next sign-in starts again at step 1, with a new browser.

Between two sign-ins no browser of the script is open.

**What the administrator sees with `-SharedBrowserProfile`.**

1. Right before the first sign-in the console rings its bell and says, once: `Browser of this run:
   one window for every sign-in, on a temporary profile of its own (never a profile of this
   computer). Leave the window open; the script closes it and deletes the profile at the end.`
2. One browser window opens with two tabs. The first is a small page of the script, headed
   `UAG-Automated-Deploy`, saying **Leave it open**. The second is the sign-in of the first
   appliance.
3. The administrator signs in at the identity provider, with the password and the second factor.
   The script sees the Admin UI appear, takes the session and closes this tab. The window stays,
   showing the page "Leave it open".
4. Every later sign-in of the run opens as a new tab of the same window. The identity provider
   already knows this browser, so the tab passes through and closes by itself within seconds.
   Nobody types anything. The console prints the same lines for every sign-in: `Opening browser for
   SAML authentication...`, `Admin page detected. ...`, `Session cookie auth confirmed ...`.
5. When the run ends, the window closes and the console says `Browser of this run closed; its
   temporary profile is deleted.` This holds after a failure and after Ctrl+C too.

```powershell
./UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx -ThrottleLimit 1 `
    -SharedBrowserProfile
```

**Why one browser for the run is a choice, and when to make it.** The script steers the browser
through a local port of the machine (section 15.9 explains it in plain words). By default this port
is open only while a sign-in is in progress. With one browser for the run it stays open for the
whole run, and all this time another program on the same machine could use it to act as the
signed-in administrator. A setting with such a side is asked for, not given unasked.

- **Add `-SharedBrowserProfile`** on the administrator's own workstation, or on an administration
  machine nobody else is signed in to. It pays most in a long cycle: a cycle of four appliances
  whose INIs turn admin SAML on has eight sign-ins, and with the switch only the first is certain
  to ask for the password.
- **Leave it out** on a machine several people sign in to at the same time (a jump host, a terminal
  server). The price is the password and the second factor at every sign-in.

The next four points are about the one browser of a run (`-SharedBrowserProfile` or
`-BrowserProfileDir`). With the default each sign-in is a browser of its own, and they do not
apply.

**When a later sign-in still asks for the password.** Whether a second sign-in passes without a
prompt is the identity provider's decision, not the script's. Its session may have ended (a long
cycle), or its policy may ask for the password or the second factor at every sign-in to the admin
application. The tab then waits for the administrator, as the first one did. Nothing is wrong: sign
in. The one browser of a run was tested with a stand-in for the identity provider and not yet
against a real one, so the first run in a lab shows what the organization's identity provider does.

**When the window is closed by hand.** Nothing fails. The next sign-in starts the browser again.
The session at the identity provider went with the closed browser, so this sign-in asks for the
password and the second factor again. Closing a tab in the middle of a sign-in is another matter:
the script waits for a sign-in which no longer comes, and after 5 minutes it asks the question
below.

**Tabs in the window of the run: the script closes only what it opened.** The window of the run is
a browser like any other, and the administrator may open a tab in it.

- After each sign-in the script closes the tabs this sign-in opened: the sign-in page, and the
  Admin UI it ended on. So no Admin UI of the script stays open on the screen.
- A tab open before the sign-in started stays open, whoever opened it. This holds for a tab on the
  Admin UI of the very appliance being signed in to as well, and such a tab is never mistaken for
  the finished sign-in.
- One limit: a tab opened while a sign-in is in progress counts as part of this sign-in and is
  closed with it. Open a tab between two sign-ins, not during one.
- The page "Leave it open" stays. Closed by hand, it is opened again at the next sign-in.
- At the end of the run the whole window closes, with every tab in it. Work meant to outlast the
  run belongs in the administrator's own browser, which the script never touches.

Before 0.10.5 the script closed every tab of this window but its own page.

**A window left behind.** A run ended from outside (its console window closed, the process stopped)
cannot close its browser. Section 13.2 says what is left and what to delete.

**The bell, and the question after 5 minutes.** These hold in both ways of signing in. A sign-in
can come after a long wait. In a cycle the sign-in on a new appliance opens 10 to 15 minutes into
its block, when the administrator may be looking elsewhere. Two things help.

The bell: the console rings right before each sign-in opens, and again when the question below
waits. With one browser for the run it rings before a sign-in which then passes by itself too; a
glance at the browser tells which kind it is. `-NoBell` turns the bell off. Whether a bell is
heard, or shown as a flash, is a setting of the terminal program.

The question: a sign-in has 5 minutes. When nobody finished it in time, the console rings and says
what to type:

```text
    [waiting] the browser login for uag1-adm.example.test was not finished in
              time. Type yes to open it again, or no, then press Enter. With
              no key within 10 minute(s) the sign-in is not opened again and
              its failure stands (-SignInAnswerMinutes; 0 waits with no
              limit). Until then a child of the block ending meanwhile is
              still judged, and the bell rings every minute.
```

The question stands right below it and waits for its answer (since 0.10.6; 0.10.4 and 0.10.5
showed it only once a key was pressed, so the console looked as if nothing were asked):

```text
  Open the browser login for uag1-adm.example.test again? (yes/no):
```

When a deployment of the same block ends meanwhile, its verdict is printed and the question is
written again below it. In a window too narrow for the line of the question, the first line says
`(the question shows at the first key)` and the question appears at the first key, as in 0.10.5.

- Only the whole word `yes` opens the sign-in again: the bell rings and the sign-in opens once
  more. `no` lets the row fail, exactly as every version before 0.10.4 did after the 5 minutes.
- While the question waits for its first key, the row and the rows behind it in this console stand
  still. A child uploading in a window of its own goes on; when it ends meanwhile it is judged, and
  after a failure its old appliance is started again.
- One sign-in is opened ten times at most; after the tenth the row fails without a question.
- The question is never asked with `-NoGuide`, and never for another kind of failure (an appliance
  which does not answer, no browser found): those fail the row at once.

**The question does not wait forever (`-SignInAnswerMinutes`).** Since 0.10.5 the question waits 10
minutes for its first key. With no key in this time the script stops waiting and says:

```text
    [note] no answer within 10 minute(s): the browser login for
           uag1-adm.example.test is not opened again, and the failure of the
           sign-in stands (-SignInAnswerMinutes 0 waits with no limit)
```

The row then fails as after a `no`, and the run goes on as after any failed row; `-Resume`
continues the row later. So with nobody at the console, a row fails 15 minutes after its sign-in
opened: 5 minutes of the sign-in, 10 of the question.

| `-SignInAnswerMinutes` | What the question does |
|---|---|
| Not given, or `10` | Waits 10 minutes for the first key, then lets the failure stand. |
| `1` to `1440` | Waits this many minutes (1440 is one day). |
| `0` | Waits with no limit, as 0.10.4 did. For a run somebody is sure to come back to. |

Three things to know about this limit:

- It ends with the first key. Once a key is pressed, the console waits for the rest of the answer
  and the Enter key, however long this takes.
- Where the console cannot tell whether a key waits (the answers come from a pipe or a file), the
  question is read at once, with no time limit.
- It is the script's own limit, and the only one a switch of the script changes. The identity
  provider and the appliance each give a login page a time of their own. A sign-in page left open
  for long has run out when the administrator comes back, whatever `-SignInAnswerMinutes` says.
  Nothing is lost by it: `yes` at the question opens a fresh sign-in.

**Three kinds of profile, and when to choose which.**

| Profile | What happens | Choose it when |
|---|---|---|
| New for every sign-in | The default, with no parameter. A new, empty browser for each sign-in, closed and deleted right after it. Every sign-in asks for the password and the second factor. No browser stays open between two sign-ins. `-FreshBrowserProfile` names this default and changes nothing. | On a machine several people sign in to (section 15.9), for a short run, or when in doubt. |
| Temporary, for the run | With `-SharedBrowserProfile`. One browser for every sign-in of the run. Its profile is a folder made at the first sign-in under the temporary folder of the system, readable by the current user alone. At the end of the run the browser is closed and the folder deleted. | On the administrator's own workstation, or on a dedicated administration machine, for a run with several sign-ins. |
| Kept between runs | With `-BrowserProfileDir <folder>`. One browser for every sign-in of the run, as with `-SharedBrowserProfile`, on a folder the administrator names, used by this run and by later runs. The script makes it at the first sign-in when it is not there (an existing folder must be empty, or one an earlier run of this script made), closes the browser at the end of each run and never deletes the folder. What the identity provider remembers in it (a remembered device, a remembered second factor) is there again at the next run. | The identity provider offers to remember the device, the tool is run often, and the folder can be kept private. |

`-BrowserProfileDir` needs no `-SharedBrowserProfile` next to it. `-FreshBrowserProfile` together
with either of the two stops the run before any work: `-FreshBrowserProfile excludes
-SharedBrowserProfile and -BrowserProfileDir: a new profile for every sign-in (the default), or one
browser for the whole run.` A kept profile, as an example:

```powershell
./UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx -ThrottleLimit 1 `
    -BrowserProfileDir ~/UAG-Automation/browser-profile
```

The console then says `Browser of this run: one window for every sign-in, on the profile folder
<folder> (kept after the run). Leave the window open; the script closes it at the end.` and, at the
end:

```text
  Browser of this run closed; its profile folder is kept:
  /home/admin/UAG-Automation/browser-profile. The cookies of the appliances
  signed in to were deleted from it (8); what the identity provider keeps
  stays.
```

**What a kept folder holds, and what the script takes out of it.** A browser writes its cookies
into its profile folder. Two kinds matter here. The cookies of the identity provider are the reason
for the switch: they are what lets the next run sign in with less typing, and they stay. The
cookies of the appliances (the admin session of each appliance the run signed in to, and its XSRF
cookie) are of no use to a later run, which gets a new session at every sign-in. Since 0.10.5 the
script deletes them from the browser right before it closes it, and the closing line gives their
count. So between runs the folder holds what the identity provider keeps, and nothing of an
appliance signed in to in a run which ended normally. Three limits:

- The deletion is a best effort. A browser which does not answer in the few seconds given keeps the
  cookies, and no warning says so; the closing line then ends at the folder name.
- A run ended from outside deletes nothing.
- What the identity provider keeps is still worth protecting. While its session lives, the folder
  is as good as a browser signed in at the identity provider. Keep it in the home folder, on a
  local disk, and delete it when it is no longer wanted (section 15.9).

A kept profile does not promise a run without a password. An identity provider may forget its
session when the browser closes, and then the first sign-in of the next run asks again; what stays
is what the identity provider chose to remember for longer. With Chrome 158 and later this is the
rule: Chrome drops a cookie with no expiry date at its next start, so a session cookie of the
identity provider no longer reaches the next run, and only a cookie the identity provider gave an
expiry date (a remembered device, "keep me signed in") does. Whether Omnissa Access sets one is not
yet proven in the lab.

A run ended from outside (its console window closed) leaves its browser open on the kept folder.
The next run with the same folder finds this browser and signs in through it; nothing has to be
closed first. A browser somebody opened by hand on the folder is another matter: close it before
the run (section 13.2 has the error it causes).

**`-BrowserProfileDir` never takes the profile of the administrator's own browser.** The folder in
which the installed Chrome, Edge, Chromium, Brave, Vivaldi, Opera, Arc or Firefox keeps its
profiles, and every folder inside it, is refused before the run does anything. The error names the
browser and gives an example of a folder which works. Three reasons:

- The script never drives the profile a person browses with. Every cookie in it, of every site the
  administrator is signed in to, would be open to the run.
- Chrome 136 and later refuse to be driven on their own default folder (a change Google made in
  2025).
- A browser already open on its own profile takes a second start as one more tab, and the script
  could not drive it.

So "an existing profile" means a folder kept for this script, filled at its first sign-in. It never
means the profile of the daily browser, and no switch changes this.

**Choosing the browser (`-Browser`).** Without the parameter the script takes the first browser it
finds:

| Platform | The order, and what happens when none is found |
|---|---|
| Windows | Chrome, Edge, Firefox. None found: the script asks for the path of a browser's program. |
| macOS | Chrome, Edge, Firefox, Chromium. None found: the same question, and after an empty answer Safari. |
| Linux | Chrome, Edge, Chromium, Brave, Vivaldi, Opera, Firefox. None found: the sign-in fails and names the browsers to install. |

`-Browser` names one, in any letter case: `Chrome`, `Edge`, `Firefox`, `Chromium`, `Brave`,
`Vivaldi`, `Opera`, `Arc` or `Safari`. Or it gives the path of the browser's program, for a browser
installed in an unusual place; on macOS the `.app` may be given, and the script takes the program
inside it. A name the script does not know stops the run before any work, with the list of names. A
path with no program behind it is noticed at the first sign-in, and the rows needing a sign-in fail
there.

```powershell
./UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx -Browser Edge
./UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx `
    -Browser 'C:\Program Files\Google\Chrome\Application\chrome.exe'
```

Chrome, Edge and the other browsers of the Chromium family (Chromium, Brave, Vivaldi, Opera, Arc)
can be the one browser of a run. **Firefox and Safari cannot.** They are driven in another way
(WebDriver; Firefox needs the `geckodriver` program), which starts a browser of its own for every
sign-in, whatever was asked for. With `-SharedBrowserProfile` or `-BrowserProfileDir` one note says
so: `[note] Firefox is driven through WebDriver, which starts a session of its own for every
sign-in: no shared browser profile in this run. Chrome, Edge and the Chromium family share one.`
Every sign-in then asks for the password, and is finished by pressing Enter in the console; there
is no limit of 5 minutes there, and so no question. Chrome or Edge is the better choice.

**On Linux** the script looks for the browser's command on the `PATH` (`google-chrome`,
`microsoft-edge`, `chromium`, `brave-browser`, `vivaldi`, `opera`, `firefox` and their usual other
spellings), then in `/usr/bin`, `/usr/local/bin`, `/snap/bin` and `/opt/google/chrome`. A browser
needs a desktop session to show its window. Before 0.10.4 no browser was looked for on Linux, and
every sign-in asked for a path.

**On a resume** the run remembers its browser: `-Browser`, the kind of profile, `-NoBell` and
`-SignInAnswerMinutes` come back from the manifest unless the resume gives them again. The three
profile parameters are one group: a resume given one of `-SharedBrowserProfile`,
`-BrowserProfileDir` and `-FreshBrowserProfile` gets none of the others back. A run started with
0.10.4 recorded no `-SharedBrowserProfile`, so its resume needs the switch given to keep one
browser (Step 6).

## 8. Verification: what "deployed" means

The script never takes OVF Tool's exit code as proof. An appliance counts as deployed when:

1. the VM exists in vCenter and is powered on (`-VCenterCredential`; skipped with `-NoVCenterCheck`).
   Since 0.11.7 the VM is told apart by its vCenter id from a VM of the same name elsewhere: the
   old VM and the VMs listed under the name right before the launch are left out, the VM folder of
   the new VM breaks a tie, and from its first proof on every later step reads the VM by its id.
   The line says how: `(<id>, new since the launch)`, `(<id>, the VM this run identified after its
   launch)`, `(<id>, the one of them in <folder>)`. Two or more VMs it cannot tell apart fail the
   check as ambiguous, each named with its power state (`vcenter.json` of the verification lists
   them);
2. `/rest/v1/monitor/stats` answers through the guarded request;
3. `uagVersion` equals the release of the OVA named in the INI, its patch level included (`26.09.1`
   is not `26.09.0`; a version with no third number counts as patch 0), or `-ExpectRelease`
   (`26.09` compares the release alone, `26.09.1` the patch level too);
4. every edge service the INI defines reports RUNNING on two reads in a row, `-VerifyPollSeconds` apart,
   within `-ServiceWaitMinutes` (default 10; after a first boot the stats lag the services by a minute or
   more, and a service re-registering with UEM after an import drops out of the stats for a while, so a read
   without a service starts the pair over instead of failing the check);
5. `quiesceMode` reads as the INI intends, or reads false where the appliance is expected in
   service (`-Mode Verify -InService`, and the checks after the un-quiesce of `-IntoService`);
6. the health URL (`https://<ip0>/favicon.ico`, or the configured `healthCheckUrl`) answers 200, or
   503 while quiesced (since 0.11.6 a user name or a password inside the URL shows as
   `https://***@host/...` in the check and in `health.txt`);
7. the applied configuration reads back equal to the INI's intent, key by key, from a map of what
   the deployment module writes (OVF properties and file pointers are listed, not compared; keys
   without a confirmed mapping are reported, never guessed; legacy keys the appliance no longer stores,
   `tls11Enabled` and `ssl30Enabled` on 26.09, are listed, not judged; the service-provider metadata
   is read from its own endpoint, since the aggregate's list stays empty).

Evidence lands under `verify/<Name>/` in the run folder. A replacement whose INI turns admin SAML on is
verified through a browser login on it, one per replacement, reused by the later steps of its row; the
deploy runs interactively for such rows.

**Check 7 in the second verification of a cycle.** The second verification leaves check 7 out on
purpose, and since 0.10.3 its line says why. After an import: `[not run] 7. configuration against
the INI: not compared after an import (the live configuration is the export's; the import's
read-back is its comparison)`. The appliance now holds the configuration of the old one, not the
INI's, so a comparison with the INI would only list the import. Without `-ImportAfterDeploy`:
`not compared again (the first verification of this row compared it, and nothing was imported
since)`. Both are the expected result. `no IniFile on the row` appears only for a row which truly
names no INI.

**Verified is not the same as in service.** The seven checks ask "is this appliance what the INI
asked for?". For an INI with `quiesceMode=true` the right answer includes "quiesced, 503 on the
health URL": the appliance passes, and no user can reach it. A cycle ends with its cut-over or its
step into service. A `Deploy` ends in service with `-IntoService` (Step 3): the appliance is
un-quiesced, 200 is required, and the seven checks run once more with check 5 expecting false and
check 7 leaving the `quiesceMode` key out. `-Mode Verify -InService` applies the same expectation
to a fleet which is in service already (Step 2).

Which INI the checks read: inside `Deploy` and `Cycle`, the INI the child read, a prepared INI
included (section 11.1). A later `-Mode Verify` reads the INI the workbook names and never a
prepared INI of a run folder; for a row whose `source` or `target` the script filled, pass
`-ExpectRelease` for check 3, and check 1 is not run.

## 9. Upgrade process options and the cut-over

Two ways to replace an appliance, chosen per run. Both export the old appliance first, verify the new
one on the seven checks, import the saved configuration with `-ImportAfterDeploy` and verify it again;
they differ in where the replacement lives and in who moves the traffic.

### 9.1 Option A: side by side, the traffic moved by quiesce (the default)

**Not yet proven in the lab.** Every live cycle of the authors so far was in place (option B). This
option is the default of the command line, not the one tried most: its first run belongs on a pair
nobody depends on (`NOT-YET-PROVEN.md`).

The replacement gets its own VM name and its own addresses; both appliances run during the change.
After the second verification the script un-quiesces the new appliance and quiesces the old one, and
the load balancer's health check moves the traffic (200 serves, 503 does not). The old appliance stays
up, quiesced, for the soak period; the rollback is a quiesce flip in the Admin UI.

What the network side provides, once, before the first run: the new addresses as members of the
pool. A quiesced appliance answers 503, so a member added ahead of time takes no traffic until the
cut-over flips the two flags. No VIP change and no member removal during the change; the old members
leave the pool when the old appliances are retired. When the pool cannot be touched at all, option B.

### 9.2 Option B: in place, block by block, no network change (`-InPlace`)

The replacement takes the addresses of the appliance it replaces, under a new VM name (or under the
old name, with `-RenameOld`, section 9.8). Per row: the
export; the old appliance shut down through the vCenter API (a guest shutdown through VMware Tools;
when the guest refuses or is still on after `-ShutdownWaitSeconds`, default 180 s, a hard power-off
only after a question, section 9.9); its addresses probed free (unless `-NoAddressProbe`); the
replacement deployed on them and verified; imported into and verified again; then un-quiesced and required to
answer 200. The new appliance is reached at the row's `Fqdn`, the name the identity provider and the
certificate know, since the shutdown freed it; an admin SAML login on it matches the registration the
old appliance had. The pool and DNS never change: the member address is the same, and the load balancer sees
a member down for the deploy (OVF Tool and the first boot, about ten minutes on 2609) and back. The
rows sharing a `Pair` value form a block and go down together when their children run in separate
windows (Windows, `-ThrottleLimit` above 1); in this console they go down one at a time. Either way a
block waits for every one of its rows to be back in service before the next block starts, so the two
members of one load-balanced pair belong in two different blocks (section 9.6).

The old VM stays powered off with its disks: it is the rollback (power the new VM off, then the old
one on). This is the one case in which the script powers a VM off; it never deletes one. `VmName`
names the old VM in vCenter when it differs from `Name`. The name check of the script refuses a new
VM whose name a VM in the VM folder the new VM goes to already carries (since 0.11.7; up to 0.11.6
a VM anywhere in vCenter; section 6, "One rule on names"). Since 0.11.7 a replacement under the
name of the old VM needs no switch when the old VM sits in another folder than the one the
replacement goes to: the old VM is then neither renamed nor deleted and stays powered off as the
rollback under its own name (section 6.7; not yet proven in the lab). With the old VM in the
folder of the replacement, only `-AllowOverwrite` lets a taken name through, and
`-RenameOld` frees the name of the old VM first (`-NoVCenterCheck`, which looks no name up, is
refused in place). Since 0.11.6 `-AllowOverwrite` lets three VMs through only: a VM which is
powered off, the old VM of the row itself, and the VM a restore of the row recorded as left by its
earlier attempt. Any other VM under the new name which is not powered off may serve, as the
appliance of another row or of none, so the dry run refuses it with any switch: `... In place the
cycle shuts down one VM for this row, its old VM, and this is another VM which is not powered off:
it may serve, as the appliance of another row or of none. So no switch lets OVF Tool replace a VM
which is not powered off and is not the old VM of the row. Power it off first (-AllowOverwrite then
replaces it), or give the replacement another name (the NewName column, or name= of its INI)`.
Neither switch lets a replacement take the name of the old VM of another row (its
`VmName`, else its `Name`): this VM serves until its own shutdown and is the rollback of its row
afterwards, so the dry run refuses it (since 0.11.6). Omnissa's script names the new VM after the
INI's `name=`, so there are four ways to name the replacement:

| The INI's `name=` | What happens to the old VM | The rollback |
|---|---|---|
| A new name (the default) | It keeps its name and stays powered off. | Power the new VM off, then the old one on. |
| The old VM's name, with `-RenameOld` (section 9.8) | It is renamed to `<its name>-old` before its shutdown and stays powered off under this name. | Power the new VM off, rename it or delete it, rename the old VM back, power it on. |
| The old VM's name, with `-AllowOverwrite` | ovftool deletes it after the export and the shutdown. | The export, with the previous OVA: a new deployment. |
| The old VM's name, the new VM in another VM folder (since 0.11.7, no switch; section 6.7) | It keeps its name in its own folder and stays powered off; two VMs carry the name. | Power the new VM off, then the old one on; tell the two apart by their ids. |

An INI naming the old VM is refused in the dry run without one of the two switches, unless the new
VM goes to another VM folder than the old one (the fourth row). `-DrainSeconds`
quiesces the old appliance, waits for its 503 and this long before the shutdown, for sessions to end
(not yet proven in the lab, the un-quiesce below included).
Since 0.11.6 the 503 is awaited on the health URL the old appliance holds, its `healthCheckUrl` as
its export of this run records it, on its own `ip0` (`/favicon.ico` when it holds none, or when the
export cannot be read, with one line saying so; of a full URL the path and query, with one line).
The drain line then reads `<fqdn>: <url> answered 503 after <n> s (out of the pool)`, or, when the
503 does not come, `answered <what came> after <n> s, 503 expected; the drain goes on`.

**The drain and a restore.** The state file records the drain quiesce (`oldVm.drainQuiesced`) before
the quiesce is sent, so a resume or a crash during a long drain never loses it. When the row fails
and the old appliance serves again, the script takes the quiesce back:

| What happened | What the script does |
|---|---|
| The shutdown step failed with the appliance still up | Sets `quiesceMode` back to false at once. |
| A restore powered the old VM on again | It boots quiesced. The script waits for its admin API (up to `-BootTimeoutMinutes`), checks the appliance answering is the old one (its `uagName`, `ip0` and `ip1` as recorded at its export), then sets `quiesceMode` back to false. |
| The restore ran while another row's chain was waiting (a block run) | The un-quiesce is left pending (`Un-quiesce pending`) and done between two rows, as soon as the step in progress ends. |
| A sibling's child timed out during the drain | The old appliance is not shut down (`[not shut down]`): the quiesce is taken back and the row waits for `-Resume`. |

The row reads action needed, and the administrator un-quiesces the appliance in its Admin UI, when:

- the login is refused (a refused login is never sent twice), or the admin API does not answer in
  time;
- the appliance answering is not the old one, or no identity was recorded at its export: nothing is
  sent to it;
- another host answers on the addresses: the run never logs in there, and the appliance is never
  un-quiesced automatically;
- an `AuthMode SAML` row has no browser session in this run, or the session is refused after the
  reboot;
- the run ended before a pending un-quiesce was done.

An appliance quiesced before the drain started (`quiesceMode` already true) is never un-quiesced by
the script.

**The guard before each launch.** Omnissa's `uagdeploy.ps1` starts OVF Tool with `--powerOffTarget
--overwrite`: a VM holding the INI's name is powered off and deleted without a question. The dry run
already looks every name up; since 0.10.0 the script looks once more right before each in-place
child starts, because minutes pass between the plan and the launch. No VM under the name: `no VM
named '<new>' in vCenter <host>: the name is free for the replacement`, and the child starts. A VM
under the name which the plan did not name stops the row: nothing is launched, the old VM is powered
on again, and the detail says which VM is in the way. Two kinds of VM pass the guard. With
`-AllowOverwrite` (the administrator accepted the deletion): since 0.11.6 a VM which is powered
off, the old VM of the row itself and the VM a restore of the row recorded, never a running VM
besides these, so a VM which appeared or was powered on since the dry run stops the launch (`... It
is not powered off, and it is neither the old VM of this row nor the VM an earlier attempt of this
row left: no switch lets OVF Tool replace such a VM, -AllowOverwrite included. Power it off in
vCenter first (-AllowOverwrite then replaces it), or rename or remove it; then -Resume`); up to
0.11.5 the switch let every VM pass. And on a resume, the half-made VM this row's own failed
attempt left behind, which the pre-flight of the resume names.

**The same question before the shutdown (since 0.11.6).** A VM in the way is, as a rule, there
before the shutdown already. So the shutdown step asks the question of the guard once more, with
the vCenter session it holds, while the old VM still runs: before the drain, before the stop
request. When the guard would stop the launch, the row ends there and the old appliance is never
shut down:

```text
    [not shut down] not shut down: the guard before the launch would stop
    'UAG5NEW' (a VM holds its name), so the old appliance 'UAG5' keeps serving
    [FAILED] UAG5NEW: not launched: a VM named 'UAG5NEW' exists in vCenter
    vc.example.test (vm-77 POWERED_ON); uagdeploy runs ovftool with
    --powerOffTarget --overwrite and would delete it. It is not a VM this run
    made or was told to replace: rename or remove it in vCenter, or power it off
    and pass -AllowOverwrite; then -Resume. Seen before the shutdown of the old
    appliance, which was not shut down and keeps serving
```

The state file then reads `shutdown` skipped and `guard` failed, the row `failed`; a rename of
`-RenameOld` is taken back (`; the old VM carries its own name '<name>' again` at the end of the
first line). The wording of the advice follows the run: with `-AllowOverwrite` the middle reads as
in the guard above, and with `-RenameOld` it reads `rename or remove it in vCenter; then -Resume`.
A lookup which cannot be made here decides nothing: the guard before the launch decides, as
before. The question costs one more name query to vCenter per row. Not yet run against a real
vCenter.

A deploy failing before the replacement is powered on (OVF Tool, the child) powers the old VM on again
and says so (`[restored]`); `-Resume` shuts it down again, by its live power state. A replacement
powered on but failed in its verification leaves both VMs in place and prints the two by-hand steps
(`[action needed]`); `-Resume` verifies it again once the cause is fixed. A replacement deployed but
no longer powered on at its verification is treated like a failed deploy: the old VM is powered on
again, and the deploy step is set back (`set back by the restore: ...` in the state file), so
`-Resume` shuts the old VM down again and deploys.

**A replacement deployed a second time is checked a second time.** The verification, the import,
the second verification and the into-service step of a row all describe one VM: the one its deploy
made. When this VM is later found off or gone and a resume deploys a new one, the records of those
steps belong to the VM before it. Since 0.10.3 they count for nothing: the new VM gets its own
seven checks and its own import before it goes into service. Earlier versions read the old
records as done, and such a new VM could go into service unchecked (a case found while the resume
plan was built, never seen on a real system). The rule holds for a run folder started with an
earlier version too. The old records are not thrown away. The state file keeps each with its time
and its files and marks it `superseded`, with a detail saying what its result was; `results.csv`
shows the same word. The note of an import the earlier VM accepted is cleared as well, so the
import is sent to the new VM. Since 0.11.6 the note of an import which turned admin SAML on is
cleared with it: the new VM, deployed from an INI which leaves admin SAML off and not yet
imported into, is signed in to with its local admin, not through a browser.

**The check before the verification.** Before anything is verified or imported on the old addresses,
the script asks vCenter: the replacement must be powered on and the old VM, by its id, powered off.
Three other answers are possible, and in none of them is anything sent to the addresses:

- **The replacement is off or gone.** The row fails at its deploy step, and the old VM is powered on
  again when it is off. `-Resume` runs the shutdown and the child again.
- **Both VMs are on** (the old VM powered on by hand, usually). The script powers nothing: either
  appliance may answer at the addresses. The row reads action needed and names the two ways on.
  Power the old VM off to go on with the replacement, or power the replacement off to roll back,
  then `-Resume`.
- **vCenter cannot be asked.** The lookup is tried three times, 5 seconds apart. A refused login is
  never sent a second time. The row reads action needed and nothing of it is changed; `-Resume`
  runs the check again.

**The admin SAML question before any downtime.** With `-ImportAfterDeploy`, the import refuses a
file which turns admin SAML on or off on the replacement unless `-AllowAdminSamlChange` is given
(section 10). The script asks this question right after the export, before the old VM is renamed
or shut down: when the export and the INI of the replacement disagree on admin SAML, the row
stops there and the old appliance keeps serving.

### 9.3 Choosing

| | Side by side (default) | In place (`-InPlace`) |
|---|---|---|
| Run on live systems | Not yet | Yes, one row at a time and in blocks of two (Windows) |
| Addresses and VM name | New for the replacement | The same addresses; a new VM name, or the old name with `-RenameOld` |
| Network change | The new addresses added to the pool once, ahead of the run | None |
| During the change | Both appliances up; the old one quiesced after the new one answers 200 | The rows of the block down for the deploy (one at a time in this console; together in separate windows) |
| Rollback | Flip the quiesce flags (old active, new quiesced) | Power the new VM off, then the old one on (after a rename: rename the new VM or delete it and rename the old one back first) |
| Needs | `Pair` values which put the rows allowed to change together in one block (both members of a load-balanced pair may share one: nothing goes down) | The vCenter API for the shutdown (no `-NoVCenterCheck`) with the rights of section 7.3; `VmName` when it differs from `Name`; `Pair` values which never put two members of one load-balanced pair in one block; a person at the console, or `-ForcePowerOff`, for a VM which does not shut down (section 9.9) |

**After either option: the last line of the checklist.** With `-RetireOld` the run prints a
retirement checklist for each replaced appliance (Step 5). Since 0.10.4 both forms end with the
same line: security workarounds are not carried over. A workaround somebody applied from the
console of the old appliance is not in the new one, which holds what its OVA holds. Section 12
("A workaround applied on the console does not survive a redeploy") says what this means and what
to do.

### 9.4 The cut-over by quiesce (option A)

Not yet proven in the lab as a whole (section 9.1). Its first half, the new appliance put into
service, is the step which ends an in-place cycle and a `Deploy` with `-IntoService`, and has run
there; the quiesce of the old appliance after it has not.

The load balancer's health check decides which appliance serves: `GET /favicon.ico` answers 200 on
an active appliance and 503 on a quiesced one, so no pool change is needed. An appliance with a
`healthCheckUrl` of its own is probed there; since 0.11.6 the cut-over probes the URL each
appliance holds, the new one read through its session and the old one from its export of this run,
each on the `ip0` of its own appliance (of a full URL the path and query only), stops before any
change when the two would be one URL, and warns when the two settings differ (Step 5, "The health
URL of each appliance"). An INI with
`quiesceMode=true` boots the new appliance quiesced, out of the pool; one without it boots it in
service, and the dry run warns (since 0.11.6). After the second verification
the script sets the new appliance's `quiesceMode` to false, waits until the appliance reports the flag
and an overall status of RUNNING (the status lags the flag on 2609: at once on a healthy appliance,
more than two minutes seen when an edge service cannot reach its back end, five minutes reported),
then waits for its health URL to answer 200; only then it sets the old appliance's `quiesceMode` to
true, waits for the status QUIESCE and for its 503. Each wait gets `-CutoverWaitSeconds` (default
300); at the end of a window the flag is the result, the status advisory, and the health URL decides.
A failure between the two sides leaves the old appliance active and says so. A failure at the old
appliance once the new one answers 200 says the new appliance is in service and what became of the
old one (since 0.11.6; Step 5, "A failure at the old appliance, after the new one serves"). A
sign-in to the old appliance which fails is such a failure too (since 0.11.22): the row reads
failed at `cutover`, both appliances serve, and `-Resume` finishes it. Both
states are read first, so a resumed run changes only what is not yet in place. Evidence:
`verify/<Name>/cutover.txt`
and the `quiesce` record in `state/<Name>.json`.

### 9.5 `-ImportAfterDeploy`, both options

`-ImportAfterDeploy` carries the old configuration into the new appliance: `uagName` becomes the new
name, the OVF network block stays the new appliance's own (the appliance never lets an import change
it), the allowed host header list is extended with the new names, `quiesceMode` stays as the INI
intends until the cut-over. Without it the new appliance keeps the configuration of its INI only; the
export of the old appliance remains the record and the rollback. A file turning admin SAML on needs
`-AllowAdminSamlChange`; the sessions after such an import are browser logins on the new appliance.
With no console no browser can open, so since 0.11.6 such a row warns right after its export and
stops at its second verification, until a `-Resume` at a console (Step 5). A resume signs in to the
new appliance through the browser only once the appliance has taken such a file (since 0.11.6):
after an import which failed before its PUT, the local admin is still on and is used; after a run
stopped between the accepted PUT and the end of the import, the record of the PUT tells the
resume to use the browser. After a PUT with no answer the script could read, the resume tries the
local admin first and opens the browser sign-in when the appliance refuses it (section 13.6).

**Who is the master of the settings?** With `-ImportAfterDeploy` a new appliance is configured twice.
First `uagdeploy.ps1` builds it from its INI. Then the import lays the configuration of the old
appliance over it. Picture a new house painted to the plan, and then painted again in the colors of
the old house: the second coat is what stays. So with the import the old appliance is the master,
and a setting changed in the INI alone does not survive. Check 7 (the configuration against the INI)
is not run again after the import, for this reason.

The import keeps five things of the new appliance: the network block, `uagName`, `quiesceMode`, the
allowed host header list, and a Kerberos realm the new appliance already holds. Everything else comes
from the old appliance.

Since 0.10.7 the script says so before anything is changed. The plan of the dry run carries a note,
and each row prints, right after its export, the settings its INI sets differently:

```
    [note] the import after the deployment sets 2 of the 101 setting(s) compared
    to the value of the old appliance, in place of the value of the INI:
      [General] sessionTimeout: INI '36000000', old appliance '600000'
      [Horizon] proxyDestinationUrl: INI 'https://cs2.example.test', old
      appliance 'https://cs1.example.test'
    (every key: import/UAG1/overwrite-preview.json; to keep a value of the INI,
    change it on the old appliance before the cycle, or on the new one after it)
```

- In a block every export runs before the first shutdown, so the list of every row stands on the
  console before any appliance goes down.
- The list is information. No row is refused on it and no question is asked.
- When the INI and the old appliance agree, one line says so.
- The console shows the first twelve keys; the file `import/<Name>/overwrite-preview.json` in the run
  folder holds all of them.
- To keep a value of the INI there are three ways: change the setting on the old appliance before the
  cycle, change it on the new one after the cycle, or run the cycle without `-ImportAfterDeploy`.

### 9.6 Blocks: what runs at the same time, what does not, and why

A **block** is a group of rows the cycle replaces together. The `Pair` column names the block: every row
with the same value in `Pair` belongs to the same block; a row with an empty `Pair` is a block of its
own. The column kept its old name so existing workbooks keep working, but its meaning changed in 0.9.0:
before, two appliances sharing a `Pair` value were replaced one after the other so one of them always
served; now they are replaced **together**. An administrator who used `Pair` for "the two appliances
behind one load balancer" must change the workbook before the first 0.9.0 cycle (the example below).

**The order of work.** Blocks run one after the other. The block whose rows carry the smallest `Order`
goes first; inside a block the rows follow their own `Order`, blank last, ties in sheet order. The dry
run prints the result as the `Cycle plan` table: `Block` is the block's rank, `Seq` the row's place inside
its block, `Pos` the row's place over the whole run. A block is finished only when every one of its
rows is done; then the next block starts. A row stopped for review or needing action stops the run
after its block; a failed row stops it too, unless `-ContinueOnError` says the next block may start
anyway. Every row of a block never started reads `notAttempted` and keeps serving; `-Resume` picks the
run up there.

**Which rows may share a block.** The rows of one block go down together in an in-place run when their
children run in separate windows, and never serve each other's traffic while they are down. So the rule
is simple: **two appliances behind one load balancer never share a `Pair` value.** Give the first members
of every pair one value and the second members another, and the load balancer always has one member
of each pair up.

A right workbook for two load-balanced pairs (UAG1 with UAG2, UAG3 with UAG4):

| Name | Pair | Order | What happens |
|---|---|---|---|
| UAG1 | A | 1 | Block 1: UAG1 and UAG3 go down together; UAG2 and UAG4 keep serving. |
| UAG3 | A | 2 | |
| UAG2 | B | 3 | Block 2, after block 1 is done: UAG2 and UAG4 go down together; the new UAG1 and UAG3 serve. |
| UAG4 | B | 4 | |

A wrong workbook for the same fleet:

| Name | Pair | Order | What happens |
|---|---|---|---|
| UAG1 | A | 1 | Block 1: UAG1 and UAG2, the two members of one pair, go down together: the pair serves nothing for about twenty minutes. |
| UAG2 | A | 2 | |
| UAG3 | B | 3 | Block 2: the same for the second pair. |
| UAG4 | B | 4 | |

The dry run cannot know which appliances share a load balancer, so it cannot refuse the wrong
workbook. It warns when one block holds every selected row (`[warn] block 1 (pair A) holds every
selected row (4 of 4): the whole fleet is out of service until its first replacement is in service;
split the rows over two Pair values unless this is intended`), and it prints the table `Blocks:`
with, per block, how many appliances are out of service together and for about how long:

```text
  Blocks:

  Block  Pair  Rows        Out of service together  About
  -----  ----  ----------  -----------------------  ------
  1      A     UAG1, UAG3  2 of 4                   22 min
  2      B     UAG2, UAG4  2 of 4                   22 min
```

The administrator reads this table before typing the phrase. `2 of 4` means two of the four
selected appliances are down at the same time while the block runs. In this console, where the
rows of a block go down one after the other, the column reads `one at a time` and `About` reads
`16 min each`. A block larger than `-ThrottleLimit` reads `up to 2 of 4 at a time`.

Side by side (option A) nothing goes down: the old appliances keep serving until each row's cut-over,
so the two members of one pair may share a block there without harm. The column then reads `none`,
and one sentence under the table says `Side by side: every row of a block is replaced in its block;
the old appliances keep serving until each row's cut-over.`

**Blocks of one.** Rows without a `Pair` run one at a time, each its own block. This is the safe
default for a fleet whose relationships are unknown to the tool. A fleet of four such rows gains
nothing from `-ThrottleLimit`; the dry run says so (`rows without Pair run one at a time ...; give rows
allowed to go down together one Pair value`).

**What runs at the same time, and what does not.** The only work running at the same time is
the `uagdeploy.ps1` children of one block: OVF Tool's upload and the first boot of each replacement, each
child in a window of its own. Everything else runs one row at a time, in this console: the exports
(seconds each), the shutdowns (one after the other, each right before its own child starts), the browser
logins, the seven checks, the import and its settle poll, the second verification, the into-service or
cut-over step. Three reasons:

- The appliance side is serial by nature. An import changes one appliance at a time and waits for its
  services to settle; a browser login needs the keyboard and one window at a time; the health checks
  of the cut-over are read in a fixed order (the new appliance must answer 200 before the old one is
  quiesced).
- The slow part is the upload and the first boot (six to eight minutes per appliance on the authors'
  test systems), and this is the part the windows overlap. The chain after the child takes about five to nine minutes per
  row; a replacement whose child ended while an earlier row's chain was running has booted by the time
  its own chain starts, so its chain is the short one.
- Predictability. The chains run in the row order of the block by default (`-TailOrder Seq`): the
  second row's chain waits for the first row's child and chain even when the second child finished
  first. An operator who prefers the chains in the order the children finish passes `-TailOrder Finish`.

In figures, the dry run's estimates with `-ImportAfterDeploy`, from the measured single-row timings of
the authors' test systems and an assumed 7.5 minutes per child when two uploads overlap: one row alone
takes about 16 minutes; a block of two with `-ThrottleLimit 2` about 22 minutes instead of 33; a fleet
of four in two blocks of two about 44 minutes instead of 66. A block larger than the limit (four rows, `-ThrottleLimit 2`) shuts its third
and fourth rows down only when a window is free and the running chain has ended; the dry run names the
wait and the block's total (`rows 3 and 4 wait, still serving, until a window is free ...; the block takes
about 39 min`). A later increment will run more of the chain at the same time; this version does not.

Measured once, on test systems (blocks of two, in place, with `-ImportAfterDeploy`): a block took
about 20 minutes, and each appliance was out of service for 15 to 20 minutes. Two uploads at once
took about 10 minutes each, longer than one alone. An organization measures its own figures on its first
block and plans the maintenance window from them.

**Why the windows need Windows.** `-ThrottleLimit` above 1 opens the children in separate windows on
Windows only. On macOS and Linux the children run in this console, one after the other, whatever the
limit says, and the dry run says so (`-ThrottleLimit above 1 needs Windows (separate windows); on this
platform the children run one after the other`). The reason is the operating system, not PowerShell,
which is the same program on every platform. On Windows every console program can have a window of its
own, and the script keeps a handle on the child process it started: it sees when the child exits and
reads its exit code, while the operator types the child's prompts in the child's window. On macOS and
Linux a process has no window of its own. A window belongs to a terminal program (the Terminal app on
macOS; GNOME Terminal, Konsole or xterm on Linux), which the script would have to drive separately, and
the child then belongs to the terminal program: the script gets no handle on it, no exit code, and no
way to tell a finished child from one waiting on a prompt. Running the children in the background
without a window is not an option either, because a child whose keyboard is redirected takes an empty
line as its answer to a prompt (the community name `public`, for example) or hangs. A later version is
planned to add two paths for macOS and Linux: prompt-free children in the background with their output
in the transcript, and a terminal window per child with an exit file in the run folder when prompts are
predicted. Until then a block cycle with windows runs from a Windows desktop. Such a cycle
has run live, and so has one stopped in its middle and resumed; both ended with every appliance in
service. More than two children at once have run live too, in a `Deploy`; a cycle has been finished
live in blocks of two at most.

**The command.** On Windows, for two blocks of two with the SNMP community name typed in each window:

```powershell
./UAG-Automated-Deploy.ps1 -Mode Cycle -Workbook ./uags.xlsx -IniFolder ./ini `
    -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 -PackageRelease 26.09 `
    -VCenterCredential $vc -InPlace -ImportAfterDeploy -RetireOld -ThrottleLimit 2 `
    -AllowChildPrompts -SkipCertificateCheck -Apply
```

Without `-ThrottleLimit` the same command runs its children in this console, one after the other, block
by block, as every 0.8.x cycle did; the blocks still decide the order and the gate. `-AllowChildPrompts`
is needed only when the INIs make the module ask something the script cannot answer for it (the dry run
lists the prompts: the SNMP community name, PFX passwords, a RADIUS or OIDC secret, an outbound proxy
password); without the switch such prompts keep the children in this console, where the operator answers
them one at a time. With `-InPlace` and `-AllowChildPrompts` an appliance is already powered off while
its window waits on the keyboard, so `-ChildTimeoutMinutes` falls to 30 unless given (the dry run says
`-ChildTimeoutMinutes 30 in effect: child prompts are predicted; give the parameter to change it`).

### 9.7 Reading a block run

What the console shows during a block run on Windows with `-ThrottleLimit 2 -AllowChildPrompts`, and
what each line means:

- `Block 1 of 2 (pair A): UAG1, UAG3` with a rule under it, then `Children: up to 2 at a time in
  separate windows`: the block starts, as a section of its own. The title names the block and its
  rows; the first line says where its children run. On the console path the line reads `Children:
  one after the other in this console`. A resumed block whose rows are all deployed has the title
  alone.
- `Sign-ins of block 1  (2 SAML rows, right before the exports of the block)`: the browser sign-ins
  of the block, when it has rows using `AuthMode SAML`. A sign-in opens per identity-provider
  group, then per appliance when a group's cookies are refused. The console rings its bell before
  each (section 7.5). By default each opens a browser of its own and asks for the password and the
  second factor, so somebody is at the console for all of them. With `-SharedBrowserProfile` all of
  them open in the one browser window of the run, and only the first sign-in of the run is certain
  to ask. Since 0.10.3 the sign-ins of block 2 are asked for when block 2 starts, not before block
  1, so they are fresh when its exports need them. A session an identity-provider group got in an
  earlier block is tried first (`[<group>] the session of <name>, held since an earlier block, is
  tried first`). A block with no such row prints nothing here.
- `[1/4] UAG1  export  (block 1, 1 of 2)`, with `export of the appliance being replaced (...)` under
  it, then the same for UAG3: every row of the block is exported first, in this console. Nothing is
  shut down yet.
- `[1/4] UAG1  shutdown  'UAG1' through vCenter`, then `[1/4] UAG1  deploy` with `UAG1NEW started in
  its own window (pid 4120); answer its prompts there: SNMP v1/v2c community name` under it: the
  first appliance is shut down, then its child starts. A window opens, titled `uagdeploy UAG1NEW
  (pair A): answer this window's prompts here`. The operator types the community name (or whatever
  the line lists) in **this window**, not in the console. The second row follows at once when a slot
  is free. Nothing is shut down before its slot is free: no appliance waits powered off. With
  `-RenameOld` the heading reads `[1/4] UAG1  rename and shutdown  'UAG1' through vCenter` and the
  `[renamed]` line follows (section 9.8). A guest which does not shut down brings the question of
  section 9.9 here, and the block waits for the answer.
- `[12:01:15] running: UAG1NEW (1.0 min), UAG3NEW (0.4 min); a window waiting on a prompt shows no
  progress`: every 60 seconds while children run and nothing else happens in the console. A child whose
  minutes grow while its window shows no OVF Tool progress is waiting on a prompt.
- `[1/4] UAG1: [OvfDeployed] UAG1NEW (7.4 min)`: the child ended with the success line. Its chain starts in
  this console, each step under its heading: `[1/4] UAG1  verification` (the wait for the admin API,
  the browser login on the new appliance when admin SAML is on, the seven checks), `import`, `second
  verification`, `into service`.
- `[2/4] UAG3: [OvfDeployed] UAG3NEW (7.9 min)` printed in the middle of UAG1's chain: a sibling's child
  ended while UAG1's chain was waiting on something, and the script collected it between two polls. Its
  verdict is written at once. Had the child failed, `[2/4] UAG3: [FAILED] UAG3NEW: exit code 1`,
  `Its transcript says:` with the lines of the child's transcript naming the error, and `[restored]
  'UAG3' powered on again ...` would print here, in the middle of UAG1's chain, and the old UAG3
  would serve again within minutes.
  UAG3's own chain still waits for UAG1's chain to end (`-TailOrder Seq`). Two waits do not collect a
  sibling: the quiesce settle of the into-service step (up to `-CutoverWaitSeconds`) and a browser login
  (operator time, up to its 5 minutes); a sibling's verdict then prints when the wait ends. The
  question after a sign-in nobody finished does collect a sibling, every 10 seconds, until its
  first key is pressed.
- `[done] UAG1: in service: ...` under `[1/4] UAG1  into service`, then `[2/4] UAG3  verification`:
  the next chain.
- `Block 1 done: 2 in service, 0 failed, 0 for review, 0 needing action, 0 not attempted (22.4 min)`:
  the block's tally. Every row done: block 2 starts. Otherwise the run stops here (`block 1 stops
  the run at UAG3 (failed); the later blocks are not attempted`), or goes on with `-ContinueOnError`
  after a plain failure, and every row of block 2 reads `not attempted`. The run then ends with the
  section `What failed` (Step 6).

**Who must be at the console, and when.** In a block cycle of four rows using `AuthMode SAML` whose
INIs turn admin SAML on, eight sign-ins open: the sign-ins of block 1 at its start (two), one
sign-in on each new appliance when its verification starts (two more, some ten to fifteen minutes
later), and the same for block 2. By default a person answers each of the eight, with the
password and the second factor: each sign-in is a browser of its own. With
`-SharedBrowserProfile` they share the one browser window of the run (section 7.5): the first
asks for the password and the second factor, and the other seven pass by themselves for as long
as the identity provider still knows the browser. How long this is, the identity provider
decides. A sign-in it does not let through waits for a person, and the bell before each sign-in
says when to look. A sign-in nobody finished within 5 minutes is asked for again (`Open the
browser login for <host> again? (yes/no)`), and the row waits 10 minutes for the first key of
the answer (`-SignInAnswerMinutes`; `0` waits with no limit). After a `no`, after 10 minutes
with no key, or with `-NoGuide`, the row fails and, in place with the replacement powered on,
leaves both VMs for the administrator (`[action needed]`); `-Resume` runs the verification
again. So a block left alone ends by itself: 15 minutes after a sign-in nobody came to, its row
has failed, and the run stops after the block instead of waiting through the night. Rows using
`AuthMode JWT` whose INIs leave admin SAML off need nobody after the passwords are typed.

A timed-out window: `[2/4] UAG3: [TimedOut] UAG3NEW still running after 30 min (pid 4188); left
running; no further launch in this block` and `[action needed] the child (pid 4188) still runs; when
its window has ended, -Resume judges its transcript ...`. The window is left open; nothing is
powered on or off for the row; no further appliance of the block is shut down (the rows still queued
read `notAttempted` and keep serving); the children already running are collected to the end and their
chains run. An unanswered prompt is the usual cause.

A child still running when the run ends or is stopped (a timed-out window, or Ctrl+C in the main
console while windows upload) is named at the end, one block per child:

```text
  [warn] UAG3NEW (pid 4188) is still running in its own window
    A -Resume of this run on this computer, once the window has ended, judges
    the row, scrubs the transcript and the package log of passwords and
    deletes the .cfg and the launch copy.
    Without a resume, by hand, once the window has ended:
```

Under it stand the four files, one per line: the transcript and the package log (`scrub of
passwords`), the `.cfg` and the launch copy (`delete`). The first sentence is the important one:
**a resume does all of it**. The list is only for a run nobody resumes. In `Deploy` mode a resume
deletes the launch copy and nothing else, and the block says so.

A resume after an interruption with windows open: the run is resumed on the **same machine**, once the
windows have ended. Each interrupted row is judged from its transcript (the success line decides; the
exit code is unknown because the window closed on its own) and from the replacement's power state in
vCenter: success line and replacement powered on means deployed, and the chain runs; anything else means
failed, and in place the old VM is powered on again. A window still running leaves its row alone
(`[action needed] ... still runs; resume when its window has ended`). A resume from another machine
leaves every such row alone too (`its child was started on <host>; this machine cannot see whether it
still runs`), because a process number means nothing elsewhere and a wrong guess would power the old VM
on against a replacement still uploading.

The state file of a row (`state/<Name>.json`) carries the block (`block`: key, index, seq, pos), the child
(`child`: pid, start time, timed out) and the step results; `results.csv` has one row per step, with
`cycle notAttempted` for the rows never started and `cycle skipped` for a row already done on a resume.
After a resume it lists the steps of the earlier processes of the run too, marked `earlier` in the
column `Process` (Step 6).

### 9.8 Renaming the old VM (`-RenameOld`)

An organization whose VM names are fixed (monitoring, backup jobs and inventory records refer to
`UAG3`, not to `UAG3-2609`) wants the new appliance under the old VM name. In place this used to
mean `-AllowOverwrite`, with which ovftool deletes the old VM and the rollback is gone. `-RenameOld`
keeps both: the old VM steps aside under another name, and the new VM takes the name. The rename is
not yet proven in the lab (`NOT-YET-PROVEN.md`): it is tried on one test appliance first.

```powershell
./UAG-Automated-Deploy.ps1 -Mode Cycle -Workbook ./uags.xlsx -Only UAG3,UAG4 `
    -IniFolder ./ini -UagDeployScript ~/uagdeploy-2609/uagdeploy.ps1 `
    -PackageRelease 26.09 -VCenterCredential $vc -InPlace -RenameOld `
    -ImportAfterDeploy -RetireOld
```

**What happens, per row.** After its export the old VM is renamed to `<its name><suffix>`: `UAG3`
becomes `UAG3-old` (`-OldVmSuffix` changes the suffix). Then it is shut down (since 0.11.6 after
one look in vCenter for a VM in the way, which otherwise stops the row with the rename taken back
and the old appliance still serving), the guard of section 9.2 confirms the name is free, and the
new VM is deployed under the INI's `name=`, which may now be
`UAG3`. The old VM stays powered off under the suffixed name: it is the rollback. Only the name in
the vCenter inventory changes; the old VM's files on the datastore keep their names. The rename
also runs when the INI gives the new VM a name of its own; the old VM is then simply marked by its
suffix.

**What the dry run shows.** One line per row from the lookup (`[<ini>] -RenameOld: the old VM 'UAG3'
(vm-1234) is renamed to 'UAG3-old' after its export, before its shutdown; the name 'UAG3-old' is
free, and the replacement takes the name 'UAG3'`), printed under the `vCenter` table; the table `In
place:` with a column `Renamed to` and the sentence `Each old VM is renamed and shut down after its
export, ...` under it; a note with the right the vCenter account needs and the rollback; and, in
the numbered steps, `rename  the old VM to <its name>-old, through vCenter` between the export and
the shutdown. The confirmation lists `RENAMES each old VM to <its name>-old`. During the apply the
row prints the heading `[1/2] UAG3  rename and shutdown  'UAG3' through vCenter`, then `[renamed]
'UAG3' (vm-1234) renamed to 'UAG3-old' after <n> s; the name 'UAG3' is free for the replacement`,
then the shutdown lines under the new name.

**The rules.**

- Only with `-Mode Cycle -InPlace`; never together with `-AllowOverwrite` (one keeps the old VM, the
  other deletes it). Both are refused before anything runs. So since 0.11.6 no line of a run with
  `-RenameOld` advises `-AllowOverwrite`: a VM in the way reads `Rename or remove it in vCenter, or
  give the replacement another name (...)` in the dry run, and `rename or remove it in vCenter;
  then -Resume` at the guard. When the VM in the way is the old VM itself, its name not freed, the
  guard says `Give the replacement another name in the INI, or rename the old VM in vCenter; then
  -Resume`: never remove it, since it is the rollback.
- The suffixed name must be free in vCenter and no longer than 80 characters. The suffix must not be
  empty, must not start or end with a space, must not hold a slash, a backslash, a percent sign or a
  line break, and is at most 40 characters long. The dry run checks.
- A rename which fails (the right is missing, the name was taken meanwhile) stops its row before
  anything is shut down: the old appliance keeps serving, and the rest of the block goes on.
- The vCenter account needs the right to rename a virtual machine (section 7.3).
- The `VmName` column keeps the old VM's own name. Once a run has recorded the VM, the script finds
  it by its vCenter id, under whatever name it carries, so `-Resume` works on either side of the
  rename.

**The rollback with a rename**, by hand in the vSphere Client, for as long as the old VM is kept:

1. Power the new VM off.
2. Rename the new VM (or delete it), so the old name is free.
3. Rename the old VM back to its own name (`UAG3-old` to `UAG3`).
4. Power the old VM on. It serves on its addresses as before, on its old release.

The retirement checklist, the vCenter startup notice and the closing line of the run name the old
VM under its suffixed name; the checklist repeats the four steps.

**When a deploy fails.** The script puts the old VM back by itself: it powers the VM on again and
renames it back when its own name is free (`[restored] 'UAG3' powered on again and renamed back from
'UAG3-old' ...; -Resume renames it, shuts it down again and deploys`). When the failed deploy left a
half-made VM under the name, the old VM cannot take the name back: it is powered on and serves
again under the suffixed name, and the row reads `[action needed]` with both names. From there
either `-Resume` goes on (the resume replaces the half-made VM), or the administrator removes the
half-made VM and renames the old one back in the vSphere Client.

**How the rename is done.** The REST API of vCenter has no rename, so the script uses the vSphere
Web Services API, the older interface every vCenter also offers (`https://<vcenter>/sdk`), with the
same vCenter credential: it logs in, starts the rename of the VM by its id, logs out, and then reads
the VM's name back through the REST API for up to 60 seconds. The password travels in the login
request only and is never logged; the session is closed whatever happens. vCenter runs a rename as
a task: when the name does not read back in time, the detail says so and points at the tasks of the
VM in the vSphere Client, where vCenter gives its reason.

### 9.9 The question before a hard power-off (`-ForcePowerOff`)

The script first asks the guest to shut down, through VMware Tools: the appliance closes its
services in order and powers itself off, usually within half a minute. Two things can keep this
from working: vCenter refuses the request (VMware Tools is not running in the guest), or the VM is
still on after `-ShutdownWaitSeconds` (default 180). What is left then is a hard power-off, which
cuts the power of the VM as pulling a plug would. Up to 0.9.0 the script did this on its own. Since
0.10.0 it asks first, in the main console:

```text
  'UAG3' is still powered on after 180 s. Force a hard power-off? (yes/no):
```

- **`yes`** (the whole word): the VM is powered off and the row goes on.
- **`no`**: no hard power-off. The row fails at its step `shutdown` with the method `declined`;
  nothing is deployed for the row; a rename already done is taken back, and so is a quiesce set for
  `-DrainSeconds`. The other rows of the block go on. After a look at the VM, `-Resume` tries the
  row again. Any other answer, Enter included, is asked again. What the no means for the VM depends
  on what came before:
  - vCenter **refused** the guest shutdown: nothing was started, the VM is left running and the old
    appliance keeps serving.
  - vCenter **accepted** the guest shutdown and the VM was still on when the window ended: the
    guest may yet finish, moments or minutes later, and power the VM off with nothing deployed. The
    script does not call this appliance serving. The row reads action needed (`[action needed] a
    guest shutdown was requested for the old VM '<name>' (<id>) and may still complete ...`) and the
    run stops after its block: check the power state in vCenter; a VM found off is powered on by
    hand, or `-Resume` finds it off and goes on with the deploy.
- When the guest finishes its shutdown while the question is open, the script notices and the row
  goes on, whatever the answer.
- In a block run the question appears in the main console and the block waits there until it is
  answered: children already running in their windows keep running, but nothing new is started.
- **With no console, or with `-NoGuide`,** nobody can be asked, so the answer is no: the shutdown is
  declined as above and the detail names `-ForcePowerOff`. After an accepted guest shutdown the
  script first reads the power state for another 30 seconds; a VM powered off by then counts as shut
  down by its guest and the row goes on. The dry run says so up front (`no console to ask at: a
  guest shutdown refused, or not done within -ShutdownWaitSeconds, is not followed by a hard
  power-off; ...`).
- **`-ForcePowerOff`** answers yes in advance: no question, the hard power-off as in 0.8 and 0.9.
  An unattended in-place cycle needs it to get past a VM which does not shut down; with the switch
  the administrator accepts for every row what the question would ask for one.
- A run folder written by an earlier version keeps the automatic hard power-off when it is resumed,
  since it was started under the old rule; a note says so.

## 10. Import: the safety rules

- The full backup is taken first; a failed backup leaves the appliance unchanged.
- Identity match: `uagName`, `ip0` and `ip1` of the file (and `ip2`, when both hold one: since
  0.11.22) must equal the appliance's. Another appliance
  is refused unless `-AllowCrossAppliance` (disaster recovery into a rebuilt appliance). The run then
  prints what the body carries from the source, and the masked secrets read back EMPTY on a rebuilt
  appliance: UEM console passwords, RADIUS shared secrets, PFX passwords and keytabs must be entered
  again. An import into another appliance is not yet proven in the lab
  (`NOT-YET-PROVEN.md`): it is tried once on a test appliance, with its console at hand, before
  a recovery depends on it.
- Nothing to compare: when neither the file nor the appliance has a value for any of the three, the
  import is refused too (since 0.11.22), since an identity nobody can check is no match.
  `-AllowCrossAppliance` lifts the refusal.
- Admin SAML guard: a file which turns admin SAML on, points it at another identity provider or
  carries metadata of another signing key for the admin IdP is refused unless `-AllowAdminSamlChange`.
  Such an import disables the local admin without the restart the Admin UI toggle performs; the
  recovery is `adminreset --adminSaml` on the appliance console. A file which changes `spEntityId`
  or `signAuthNRequestWithAdminCert` of the admin sign-in draws a warning (since 0.11.22): the
  identity provider knows the appliance by these two, and a sign-in it does not recognize fails. The same IdP (the same signing key)
  whose copy in the file carries a CA:TRUE signing certificate while the appliance holds the repaired
  CA:FALSE copy is imported with the appliance's own metadata kept, and the result says so. A file
  which would put a CA:TRUE signing certificate onto an appliance of 26.06 to 26.09.0 is the subject
  of section 10.1.
- A file exported from a quiesced appliance (`quiesceMode: true`) quiesces the target; `-ClearQuiesceMode`
  imports it un-quiesced.
- Not carried by any import: the two interface certificates with their private keys, PFX material,
  keytabs, admin users and the write-only syslog fields. The appliance never returns them. The `ssh*`
  keys and the auth-method objects are carried, as side objects read back separately.

### 10.1 The IdP metadata repair (`-RepairIdpMetadata`)

**The problem, in plain words.** An appliance trusts its identity provider through one file, the IdP
metadata, and inside it through one certificate: the signing certificate. Unified Access Gateway
26.06 to 26.09.0 look at one mark in this certificate. A signing certificate marked CA:TRUE ("this
certificate may sign other certificates") is dropped from the admin SAML sign-in, without a
message. Omnissa Access, among others, publishes such a certificate. What follows is a lockout:
admin SAML is on, so the local admin cannot sign in; the SAML sign-in answers "Invalid
credentials"; nobody reaches the Admin UI until `adminreset --adminSaml` is run on the appliance
console.

**26.09.1.** The release notes of Unified Access Gateway 26.09.1 list this behavior as resolved
(UAG-14582: "Admin UI SAML authentication fails when all signing certificates in the identity
provider's metadata have Basic Constraints set to CA:TRUE"). Since 0.11.17 this script leaves such
metadata alone for 26.09.1 and later; "26.09.1 and later" below says how. The re-wrapped copy, for
26.06 to 26.09.0, is the form the same notes name as the workaround: a signing certificate marked
CA:FALSE.

**The lasting fix is on the identity provider's side:** metadata whose signing certificate is a
leaf certificate (CA:FALSE). The same certificate signs for every application connected to the
identity provider, though, so changing it is a planned change across all of them.

**What the script offers meanwhile.** A re-wrapped copy of the metadata: the same document, in
which the certificate marked CA:TRUE is replaced by a new certificate marked CA:FALSE holding the
very same public key. The key is the same, so everything the identity provider signs still
verifies. The mark is gone, so the appliance accepts the certificate. Nothing changes at the
identity provider or at any other application.

The new certificate is issued by a throwaway key the script creates in memory and discards at once.
The identity provider's private key is never involved, and no private key is written anywhere. Every
other byte of the document stays as it was. The new certificate is valid for ten years.

**Consent.** The script never does this on its own. Either of these is the administrator's yes:

- `-RepairIdpMetadata` on the command line;
- on a console, the whole word `yes` at one question, asked the first time such a certificate is
  found:

```text
  Re-wrap the IdP signing certificate as CA:FALSE for this run? (yes/no):
```

The answer holds for every appliance of the run, and the question is not asked a second time. With
no console, or with `-NoGuide`, nothing is asked: no switch means no consent. A `yes` typed during a
guided dry run puts `-RepairIdpMetadata` on the command line the script prints afterwards.

**Where it applies.** Only where the mark does harm: the identity provider of the admin sign-in
(the one `adminSAMLSettings` names), on Unified Access Gateway 26.06 to 26.09.0. A release the
script cannot read counts as one of them. On an older release nothing happens and nothing is
printed.

**26.09.1 and later (since 0.11.17).** Omnissa's release notes of 26.09.1 list the defect as
resolved (UAG-14582), and a test appliance of 26.09.1 took the original metadata of Omnissa Access in
place. So for an OVA or an appliance of 26.09.1 or later the script re-wraps nothing and refuses
nothing; `-RepairIdpMetadata` makes no copy for such a release. The dry run of a `Deploy` or a
`Cycle` gives one warning per row instead: a fresh deployment of 26.09.1 with such metadata is not
yet proven in the lab (`NOT-YET-PROVEN.md`, 1116-1). After the first boot, an admin SAML
sign-in is the check; `adminreset --adminSaml` on the console of the appliance is the way back. The
release comes from the name of the OVA with its patch number (`26.09.1.0` in the name); a name with
no release in it counts as one of 26.06 to 26.09.0, as before.

One thing to know when the metadata of a running appliance changes, whatever its release: an
upload of new IdP metadata in the Admin UI is taken by the admin sign-in only once admin SAML is
turned off and on again (seen on 26.09.1). A sign-in right after the upload proves nothing when
the old and the new file hold the same public key.

| Mode | When | With consent | Without consent |
|---|---|---|---|
| `Deploy`, and the deploy of a `Cycle` | The INI turns admin SAML on (`[adminSAMLSettings] enable=true`), and the `metadataXmlFile` of its admin identity provider carries such a certificate. | The prepared INI (section 11.1) points at a re-wrapped copy in the run folder. The dry run computes the copy and names it in the plan; `-Apply` writes it. | The row is refused in the dry run. Nothing is deployed. |
| `Import`, changing the admin sign-in | The file turns admin SAML on, or points it at another identity provider or key, with such a certificate. Such an import already needs `-AllowAdminSamlChange` (section 10). | The body sent to the appliance carries the re-wrapped copy; the copy is also saved in the run folder. | The row is refused at the step `admin-saml`. The appliance is unchanged. |
| `Import`, same certificate on both sides | The file and the appliance hold the same certificate marked CA:TRUE. | The body carries the re-wrapped copy, which repairs the sign-in. | The import goes on unchanged, with a warning: nothing gets worse. |
| `Export` | An exported IdP metadata document carries such a certificate. | A re-wrapped copy is written next to it, for an upload in the Admin UI or for an INI. | One note names the switch. An export is never refused. |

Where the copies live, always inside the run folder:

- `Deploy` and `Cycle`: `deploy/<Name>/<file name>-rewrapped.xml`
- `Import`: `import/<Name>/<host>-SAML-IdP-<entity>-<stamp>-rewrapped.xml`
- `Export`: `export/<Name>/<exported name>-rewrapped.xml`

Each repair prints one line with the facts: the identity provider, how many certificate values were
re-wrapped, the start of the public key's fingerprint (unchanged), and both expiry dates.

**In a cycle.** A cycle asks nothing in the middle of its work. The INI side is settled in the dry
run, as for `Deploy`. The import side is known only once the old appliance is exported. When

- the export has admin SAML on with such a certificate,
- the INI of the replacement leaves admin SAML off,
- the run has `-ImportAfterDeploy` and `-AllowAdminSamlChange`, and
- there is no consent,

the row is refused right after its export, before anything is renamed or shut down, and the old
appliance keeps serving. `-Resume` with `-RepairIdpMetadata` goes on. A cycle started with the two
switches and without `-RepairIdpMetadata` says so in one note at its start.

**What is never changed.** The administrator's INI, the metadata file it points at, the exported
files, the file being imported, and the identity provider.

**An interim measure.** The copy is made again whenever the identity provider rotates its signing
key: a new run with the switch. The upgrade to 26.09.1 ends the need for it: upload the original
metadata there, turn admin SAML off and on once, prove the sign-in from a second browser with the
first session still open, then drop the switch. The identity provider keeps its signing certificate.
The script says so once per run.

**The common case needs none of this.** A replacement deployed from an INI whose metadata is
already accepted (CA:FALSE, or re-wrapped earlier), importing an export which carries the original
CA:TRUE copy of the same identity provider, keeps the appliance's own copy, as before (section 10).

**Two limits.**

- A metadata document carrying an XML Signature: the re-wrap changes a certificate value, which
  invalidates the signature. The dry run warns, and what the appliance does with such a document is
  not tested.
- The method is the one of the standalone tool `Repair-UagIdpMetadata.ps1`, proven in the authors'
  lab with Omnissa Access. Its use inside this script is new in 0.10.2: try it on one appliance
  first, and check the admin sign-in there before the rest of the fleet.

## 11. Deploy: what the dry run refuses

Before the rules below are applied, the script fills the vSphere keys an INI lacks (section 11.1)
and settles the Workspace ONE Intelligence credentials (section 11.2); the rules then read the
prepared INI, and their line numbers stay the lines of the administrator's own file.

The dry run refuses an INI with any of the following. Nothing is deployed until it is fixed.

| Refused | Why |
|---|---|
| A value in double quotes | The appliance discards the whole configuration at first boot and comes up factory-default, while the module prints "deployed successfully". |
| The combined `[Airwatch]` section with SEG or Content Gateway flags | The module builds an invalid configuration. Use separate sections. |
| One of five `[General]` keys (`sshEnabled`, `sshPasswordAccessEnabled`, `sshKeyAccessEnabled`, `tlsPortSharingEnabled`, `dsComplianceOS`) with a value other than `true` or `false` | The vSphere script rejects `yes`, `on` and `1` for these five. No other boolean of an INI is judged, but two: a `quiesceMode` with another value is a warning since 0.11.22 (the appliance would boot in service), and `signAuthNRequestWithAdminCert` is one since 0.11.14 (section 13.3). |
| A key before any `[section]`, or `key = value` with a space before `=` | The module drops the line. |
| A `[General] name` over 32 characters, or holding a quote of any kind, a backtick, a `$` or a control character | `uagdeploy.ps1` rejects a long name; the other characters are refused since 0.10.1. |
| A password, or the word `PASSWORD`, inside `target=` | Passwords never go into an INI. |
| `deploymentOption` not matching the addresses (`ip1`, `netmask1`, `ip2`, `netmask2`; the names of the networks do not count), a missing file pointer, an OVA older than `-PackageRelease` | The deployment would fail or deploy the wrong release. |
| `cgConfigurationId` in a Content Gateway section, `memConfigId` in a SEG section | The module reads `cgConfigId` and `memConfigurationId` only, and the gateway would deploy without its configuration ID. |
| A Web Reverse Proxy without `proxyPattern`, a Tunnel without `tunnelConfigurationId` or `organizationGroupCode` | The module ends the whole deployment there, inside the child. |
| A VM name or address used twice; a VM of the same name in the VM folder the new VM goes to (since 0.11.7; a VM of the name in another folder is a note, not a refusal); an address already answering | The deployment would overwrite or collide. `-AllowOverwrite` and `-AllowAddressInUse` change the last two into warnings; in a cycle `-AllowOverwrite` holds only for a VM which is powered off and is no old VM of a row, in place also for the old VM of the row itself and the VM a restore of the row recorded (since 0.11.6). Since 0.10.8 two rows may name one INI, each with its own `NewName` and override columns (section 4.4); the names and addresses compared are the ones each row would deploy. |
| In a cycle, a new VM named like the VM it replaces (side by side), or like the old VM of another enabled row (side by side and in place); the name in `VmName`, else `Name`, letter case ignored. A row whose INI targets another vCenter Server takes no part. Under `-NoVCenterCheck` every row with a `Name`, enabled or not, and for a row outside the run also the VM of its own deployment (`NewName`, else `name=` of its INI) | OVF Tool would power off and delete an appliance the cycle keeps (since 0.11.6, section 6, choice 2). No switch lifts it, `-NoVCenterCheck` included. |
| In place, a VM under the new name which is not powered off and is neither the old VM of the row nor the VM a restore of the row recorded | It may serve, as the appliance of another row or of none, and OVF Tool would power it off and delete it (since 0.11.6). No switch lifts it, `-AllowOverwrite` included: power the VM off first, or give the replacement another name. |
| On a resume, a row whose replacement the run launched under another VM name than the plan names now | A resume continues the replacement its run deployed and finds it by this name (since 0.11.6). Put the name back in the `NewName` column or the `name=` of the INI, or start a new run. |
| A VM folder named by `[General] folder` (in the INI or a workbook column) which the datacenter of the `target` does not hold, or which the vCenter account of the run cannot see | OVF Tool would stop at the deployment, in place after the old appliance is shut down (since 0.11.6, section 6, choice 3). Not checked under `-NoVCenterCheck`; a folder the script cannot check is a warning. |
| An `ipMode0`, `ipMode1` or `ipMode2` the module does not know, an IPv6 address with no `v6ipprefix0`, `v6ipprefix1` or `v6ipprefix2` beside it, or a static mode with no address, or an IPv4 address with no netmask (since 0.11.22) | The module knows eleven modes, and ends the deployment inside the child at an address with no netmask or prefix; in place the old appliance is off by then. |
| `dsComplianceOS=true` without `passwordPolicyMinLen=15` and `passwordPolicyMinClass=4` (since 0.11.22) | With the OS compliance mode the module stops at every other value of the two. |
| Two rows whose names give one file name (`uag/1` and `uag_1`), or a selected row with a filled cell and a blank `Fqdn` (since 0.11.22) | The two rows would share one state file and one folder; the other row names no appliance (section 4). |
| A blank `IniFile` with no export of the row: no baseline and no export in a run folder, or (since 0.11.6) every run folder holding one passed over, or, on a resume, only exports of runs started at or after the run being resumed | There is nothing to deploy from. `-Mode Export -SaveBaseline` makes the baseline (section 4.5), or `IniFile` names a kept INI. A run folder is passed over when its export was made with `-Redact` or `-AdminUIINI`, did not complete, or its records cannot tell. A `CloneFrom` naming no row of the workbook is refused the same way. On a resume a row whose source is no longer found deploys the INI its run prepared instead, when the run folder holds exactly one (section 4.5). |
| An override column the script cannot use: a password or a secret, `[General] name`, a `target` with a password, a `source` URL with a user name, a line break in a cell, two columns for one key | A secret never belongs in the workbook, and the rest would not deploy what the sheet says (section 4.4). |
| A `NewName` the script cannot use as a VM name (over 32 characters, a quote, a backtick, a `$`, a line break) | The VM would not deploy under it. A `NewName` different from the INI's `name=` is no refusal since 0.10.7: it names the VM (section 4.1). |
| A missing `target`, `ds` or `source` the script could not fill; in place, a missing network key (also with `-NoPlacementDiscovery`); an INI holding a password which a fill would copy | Section 11.1. |
| Workspace ONE Intelligence settings without their credentials file | Section 11.2. |
| An INI turning admin SAML on whose identity-provider metadata carries a signing certificate marked CA:TRUE, with an OVA of 26.06 to 26.09.0 and no consent to the re-wrap | The new appliance would come up with no working admin sign-in (section 10.1). |
| In place, several VMs under the name of the VM being replaced | The script never guesses which VM serves the appliance. |
| With no console, at `-Apply`: a row whose child would ask for something | Nobody could answer it (section 3.6). |

The INI check names the line and the key of each finding, never the value. A `source` which is an
http(s) URL is accepted with a warning: OVF Tool reads it in the child, and the script does not fetch
it. CEIP is turned off on every new appliance by the named `-ceipEnabled false` parameter the script
passes to the module.

The dry run also lists the prompts the module will still raise inside the child:

- the SNMP v1/v2c community name, when `[SnmpSettings] version=V1_V2C` and
  `[General] snmpEnabled=true`;
- the SNMP v3 passwords, when `version=V3` with a `securityLevel` of `AUTH_NO_PRIV` or `AUTH_PRIV`;
- PFX passwords, RADIUS and OIDC secrets, the outbound proxy password.

Such prompts keep the children in this console, one after the other, unless `-AllowChildPrompts` puts
them in the child windows (Windows, `-ThrottleLimit` above 1).

### 11.1 Placement discovery and the prepared INI

A deployment INI tells OVF Tool where the new VM goes. Five kinds of keys in `[General]` say so:

| Key | What it says |
|---|---|
| `target` | The vCenter, the datacenter and the cluster (or the ESXi host), written as a `vi://` locator |
| `folder` | The VM folder inside the datacenter, as a path (`Prod/UAG`). Optional: without it the new VM is created at the top level of the datacenter |
| `ds` | The datastore |
| `netInternet`, `netManagementNetwork`, `netBackendNetwork` | The port group of each network adapter: one, two or three, by the INI's `deploymentOption` |
| `source` | The OVA of the new appliance |

In an INI for a two-NIC appliance they read, for example:

```text
[General]
source=euc-unified-access-gateway-26.09.0.0-<build>_OVF10.ova
target=vi://administrator%40vsphere.local@vc.example/DC1/host/Cluster1
ds=Datastore1
netInternet=DMZ-Internet
netManagementNetwork=DMZ-Mgmt
```

Up to 0.9.0 the administrator typed every one of them into every INI, and a mistyped name surfaced
only when OVF Tool ran. Since 0.10.0 `Deploy` and `Cycle` fill the keys an INI lacks. An INI
exported by this script has empty OVF keys; the script fills `target`, `ds` and the networks, and
`-OvaPath` gives `source`. Only `name=` (and new addresses side by side) is typed by hand
(section 4.2).

**Where the values come from.** A replacement nearly always goes where the appliance it replaces
lives. So the script looks the VM being replaced up in vCenter, by the row's `VmName`, else its
`Name`, and reads its placement. What is read, all of it through the vCenter API and all of it read
only:

- the VM itself: its name, its id, its power state, its disks and its network adapters;
- the datastore of its first disk, for `ds`;
- the port group of its first, second and third network adapter (Internet, Management, Backend),
  for the network keys; only the adapters the INI's `deploymentOption` has are filled, so a third
  adapter of the old VM never lands in a two-NIC INI;
- its datacenter, its cluster with the DRS setting of the cluster, and its ESXi host, for `target`;
- since 0.11.3, its VM folder, for `folder` (below, "The VM folder").

DRS (Distributed Resource Scheduler) is the vSphere cluster feature which chooses the ESXi host for
a VM. With DRS on, naming the cluster is enough. With DRS off nobody chooses, so OVF Tool has to be
told the host as well; this is why the script reads the setting.

**What is never changed.**

- The administrator's INI file. It is never written, not by one byte. The fills go into a copy, the
  prepared INI (below).
- A key the INI holds. A value present stays as it is. Five exceptions, each asked for by the
  administrator and each named in the plan: `-OvaPath` sets `source` for every selected row;
  `-IntelligenceCredentials` replaces a pointer to a file which does not exist (section 11.2);
  `-RepairIdpMetadata`, or a yes at its question, points `metadataXmlFile` of the admin identity
  provider at a re-wrapped copy in the run folder (section 10.1); since 0.10.7, a `NewName` cell
  of the workbook sets `name` (section 4.1); and, since 0.10.8, a filled cell of an override column
  sets its key (section 4.4). One more change is the script's own and is named in the
  plan too: a real password in a line the deployment package never reads is left empty in the copy
  (below, "Asterisks are not a password").
- The VM being read, and everything else in vCenter. The discovery only reads.

**On a console** the placement found is shown, and one question decides:

```text
  uag3-2609.ini: [General] target, ds, netInternet, netManagementNetwork
  missing; reading the placement of VM 'UAG3' from vCenter vc.example

  The appliance being replaced, VM 'UAG3' (vm-1234, POWERED_ON), in vCenter vc.example:
    datacenter : DC1
    VM folder  : Prod/UAG
    cluster    : Cluster1 (DRS on)
    ESXi host  : esx2.example.test
    datastore  : Datastore1
    networks   : netInternet = DMZ-Internet
                 netManagementNetwork = DMZ-Mgmt
  Missing in uag3-2609.ini: [General] target, ds, netInternet,
  netManagementNetwork. The INI names no VM folder either ([General] folder).
  Deploy the new UAG3-2609 to the same placement? (Y/n):
```

Enter (yes) takes the placement shown, the VM folder with it. `n`, or no VM to copy from (a first
deployment, a name not found), opens numbered lists read from vCenter, one after the other: the
datacenter, the cluster (with `DRS on` or `DRS off` beside each name, and an entry for a
standalone ESXi host), the ESXi host when DRS is off, the VM folder (each folder by its path,
entry 0 for the top level of the datacenter), the datastore (with its type and free space), and
one port group per network adapter (entry 0 leaves the key unset). For the following rows on the same vCenter one question
offers the same answers again (`Use the same answers for the new <vm>? (Y/n)`).

**With no console** (or with `-NoGuide`) nothing is asked: the placement found is used, and the plan
names every value. A `target`, `ds` or `source` which could not be found stays an error, as before.
A network key which could not be found is a warning for a side-by-side row (Omnissa's script does
not insist on it) and an error for an in-place row (0.10.1): in place the old appliance would be shut
down before OVF Tool met the gap, so the dry run stops the row and the administrator writes the key
into the INI, or answers the placement questions on a console.

**The VM folder (since 0.11.3).** In the vSphere Client, the view "VMs and Templates" shows every
VM inside a tree of folders under its datacenter. A VM sits either in one of these folders or
directly under the datacenter, at its top level. OVF Tool creates a new VM at the top level
unless it is told a folder. The INI key for it is `folder`, a path under the datacenter:

```text
folder=Prod/UAG
```

So a replacement deployed with no `folder` key ends up at the top level, even when the appliance
it replaces sits three folders down, and somebody drags it into place afterwards. Since 0.11.3
the script reads the VM folder of the appliance being replaced, together with the rest of its
placement, and writes it into the prepared INI. The rules:

| The INI of the row | What happens to `folder` |
|---|---|
| Lacks `target` and names no `folder` | The VM folder of the VM being replaced is read and filled. The plan lists `folder  Prod/UAG` under `From VM <old vm> (...):`. |
| Lacks `target`, and the old VM sits at the top level | No `folder` key is written. The plan says `folder: no VM folder; the new <vm> is created at the top level of its datacenter, as the placement it copies`. |
| Names a `folder` | Kept as written. No folder is read; since 0.11.6 the dry run checks the folder exists (section 6, choice 3). |
| Names its own `target` | No folder is read and none is filled: the folder of another VM is never put under a target the administrator wrote. |
| A workbook column headed `[General] folder` has a value for the row (section 4.4) | This value is the folder. No folder is read; since 0.11.6 the dry run checks it exists. |

On a console the folder is one line of the placement shown, and part of the one question: yes
takes it with the rest. After a no, the folders of the datacenter are a numbered list of their
own, the folder of the old VM marked as the default; entry 0 is the top level. A datacenter
with more than 300 VM folders lists the first 300 and says so; a folder not listed is named in
the INI or in the workbook column.

When the folder cannot be read, nothing stops. The placement shows `VM folder  : not read`, the
row is prepared without a `folder` key, and one note says where the new VM goes: `folder: the VM
folder was not read (<reason>); the new <vm> is created at the top level of its datacenter
unless a folder is named, in the INI ([General] folder) or in a workbook column of this name`.
The usual reason is a vCenter account which may not read the folders (section 7.3).

How the folder is found: the vCenter API does not say which folder a VM is in. The script asks
the folders one after the other, from the top down, "is this VM in here?", and matches the
answer on the id of the VM, so another VM of the same name in another folder is never taken for
it. All of it is read only.

**Which vCenter.** The one named in the INI's `target`. An INI without a `target` needs `-VCenter
<host[:port]>`; on a console the script asks for it once (`vCenter Server for <ini>, whose INI
names none in target ...`) and uses the answer for every such row. The vCenter credential is needed
at this point, already in the dry run: `-VCenterCredential`, or one prompt on a console. With no
console and no credential nothing is discovered, a warning says so, and the missing keys are errors.

**The target the script builds** reads `vi://<user>@<vcenter>/<datacenter>/host/<cluster>`. It
never holds a password; the launch copy adds the password for the child and is deleted afterwards,
as for every INI. The user is the vCenter user of the run. Every part is percent-encoded the way OVF
Tool expects (`Site A` becomes `Site%20A`, the `@` of the user `%40`). Two cases need more than the
VM tells:

- **DRS off.** On a cluster without DRS, OVF Tool needs to be told the ESXi host too. The script
  reads the DRS setting of the cluster and appends the host of the old VM
  (`.../host/Cluster1/esx2.example.test`); the placement shown says `DRS off: OVF Tool needs the
  ESXi host`.
- **A datacenter inside a vCenter folder.** The API does not tell the folder above a datacenter.
  When the vSphere Client shows the datacenter inside a folder (`Prod/Site A`), `-DatacenterFolder
  "Prod/Site A"` names it. On a console the script asks once per datacenter (Enter means the top
  level). With no console and no parameter the top level is assumed and the plan says so (`target:
  the datacenter 'DC1' is taken at the top level of vCenter; -DatacenterFolder names a vCenter
  folder above it`); a wrong guess shows as a locator error of OVF Tool in the child.

**The OVA.** `-OvaPath <file or URL>` sets `source` for every selected row, in place of whatever each
INI says; the plan names each row whose own `source` it replaces. Without it each INI's own `source`
counts, and a row with none is asked for the OVA once per run on a console (the answer serves every
such row). A file must exist; an `http://` or `https://` URL is handed to OVF Tool as it is, which
then fetches the OVA itself; a URL with a user name or a password in it is refused. An INI's own
`source` is the administrator's: when it is such a URL the dry run warns (`source is a URL with a
user name or a password before its host (hidden) ...`), the row is deployed as written, and every
line and file of the run shows the URL as `https://***@host/...`, never with its user or password.

**The prepared INI.** The fills are edits of single lines in a copy of the INI's text: an empty key
gets its value, a missing key is added right below its section header, and every other line stays
byte for byte as the administrator wrote it. During a dry run the copy lives in memory only:
nothing is written under the output folder. With `-Apply` it is written to
`deploy/<Name>/<vm>.prepared.ini` in the run folder, and the child deploys from it. The dry run's
rules, the child and check 7 of the verification all read the prepared INI, so what was checked is
what is deployed. (A later `-Mode Verify` is another matter: it reads the INI the workbook names,
never a prepared INI; see the note at the end of this section.) The plan lists every fill below the
validation table, in groups by where each value came from:

```text
  Prepared INI for UAG3: 5 keys set
    (uag3-2609.ini is the source; it is not written)

    From -OvaPath:
      source                /srv/ova/euc-unified-access-gateway-26.09.0.0-12345678_OVF10.ova
    From VM UAG3 (DC1, Cluster1, DRS on):
      target                vi://administrator%40vsphere.local@vc.example/DC1/host/Cluster1
      ds                    Datastore1
      netInternet           DMZ-Internet (NIC 1)
      netManagementNetwork  DMZ-Mgmt (NIC 2)
```

The heading of a group says once what holds for all of its keys (for a VM: the datacenter, the
cluster, the host and DRS of the target built from it); what a key says alone stands in
parentheses behind its value, or under it. A value is never cut across two lines: a long target
stays whole, and the window may wrap it. Sections left out, keys left empty and notes follow
under `Left out:`, `Left empty:` and `Notes:`.

A row whose INI is complete gets no prepared INI and deploys from the administrator's file, as in
every earlier version. `-Resume` reads the prepared INI of the run folder again: the same placement,
and no question a second time, even when the administrator's INI changed meanwhile (a warning says
so; deleting the `.prepared.ini` file before the resume prepares the row anew).

**No secret in the prepared INI.** The run folder must hold no password. An INI with a password
inside `target` (`-AllowPasswordInTarget`), with a value under a key ending in `password`, `secret`,
`passphrase` or `pwd`, with a value under `accessKey` (the RSA SecurID access key) or
`communityName` (the SNMP community name), or with a `source` URL carrying a user name or a
password is therefore deployed as it is or not at all: when a fill would have to copy such an INI,
the dry run stops and names the keys, never the values. The remedy is to take the value out of the
INI (the module asks for a password inside the child, and `-UemPassword` hands the UEM ones over),
or to write the missing vSphere keys into the INI by hand.

**Asterisks are not a password (since 0.10.7).** An export writes `*****` where the appliance holds
a secret, as a bank statement prints `****1234` for a card number: the stars show a secret exists
and give nothing away. So a line like `apiServerPassword=*****` is no reason to warn and no reason to
stop. The script tells three cases apart, by what Omnissa's deployment package (26.09) does with the
line:

| The line in the INI | What the package does with it | The dry run | The prepared INI |
|---|---|---|---|
| Asterisks under `apiServerPassword`, `outboundProxyPassword`, `sharedSecret` or `sharedSecret_2` | Nothing. It never reads these lines: it asks for the value, or takes it from a parameter. | Says nothing. | Keeps the line as it is. |
| A real value under one of these four keys | Nothing, for the same reason. | Warns: a secret sits in a plain file; remove it. | Leaves the line empty and names it in the plan. The deployment is the same, and the copy holds no secret. |
| Asterisks under `accessKey` of `[SecurIDAuth]` or `clientSecret` of `[OpswatEndpointComplianceCheckSettings]` | Reads the line and sends the asterisks to the appliance as the value. | Warns: the setting will not work until the real value is entered. | Keeps the line as it is. |
| A real value under these two keys, or under any other key of the paragraph above | Reads it, or may read it. | Warns. | Refused, as described above. |

A line is left empty only in a prepared INI, so only when something else changes the INI. The plan
then reads `Prepared INI for <Name>: <n> keys set, 1 key left empty` and, under `Left empty:`,
`[<section>] <key>  a credential-like value the module never reads from an INI ...`. The four keys were checked
against the 26.09 package; with another release of the package, the plan line is the place to look.

**A file which is not UTF-8.** "Every other line stays byte for byte" holds for a UTF-8 file. An INI
saved in an older encoding (Windows-1252, for example, with an umlaut in a port group name) cannot
be copied faithfully, so the dry run refuses to prepare it and names the first such line (`the INI is
not UTF-8 text (line <n> holds a byte which is no UTF-8 text ...)`); saving the INI as UTF-8 settles
it. An INI deployed as it is gets a warning for the same lines, since Omnissa's module reads the file
as UTF-8 too and the value would reach the appliance with a wrong character.

**A later `-Mode Verify` reads the administrator's INI.** `Deploy` and `Cycle` verify the new
appliance against the INI the child read, the prepared INI included. `-Mode Verify`, run later on
its own, reads the INI the workbook names and never a prepared INI of a run folder. For a row whose
keys the script filled this has two effects: without a `source` in the INI, check 3 has no release
to compare (pass `-ExpectRelease 26.09`), and without a `target` in the INI, check 1 is not run (the
INI names no vCenter). The other checks are the same.

**Turning it off.** `-NoPlacementDiscovery` reads no placement from vCenter: no `target`, `ds`, VM
folder or network key is filled, and a missing `target` or `ds` is an error, as in 0.9.0 (with it,
`-VCenter` and `-DatacenterFolder` print `[ignored] -VCenter: -NoPlacementDiscovery reads no
placement from vCenter.`). A missing `source` is no part of the placement: `-OvaPath` still sets
it, on a console the script still asks for the OVA once (above, "The OVA"), and with no console,
or with `-NoGuide`, it is an error too. A missing network key is left as the INI has it side by
side. In place it is an error since 0.10.2: OVF Tool would otherwise choose the network after the
old appliance is shut down. The VM-name lookup and, since 0.11.6, the check of a VM folder the
INI names still run: they are no part of the placement. `-NoVCenterCheck` makes no vCenter call
at all, so nothing is discovered or checked either. A row whose INI already holds every key causes
no vCenter read for the placement.

### 11.2 Workspace ONE Intelligence credentials

Some INIs connect the appliance to Workspace ONE Intelligence. Such an INI has a settings section,
`[WorkspaceOneIntelligenceSettings1]` (numbered from 1), with a `name` and an
`encodedCredentialsFile` pointing at the credentials file downloaded from the Intelligence console,
and one or more sections which use the settings by name: `[WorkspaceOneIntelligenceDataSettings]`,
`[WorkspaceONEIntelligenceRiskScoreEndpointComplianceCheckSettings]` or
`[EICEndpointComplianceCheckSettings]`.

The appliance never gives the credentials back, so an INI made from an export names the settings
but has no file to point at. Omnissa's module stops the deployment on this, inside the child; in
place the old appliance would already be down. The script therefore settles it before anything
starts, for each settings name without a file, in this order:

1. `-IntelligenceCredentials @{ 'name' = 'path to the file' }` fills the pointer; the settings
   section is created when the INI has none. For unattended runs.
2. `-NoIntelligence` leaves Workspace ONE Intelligence off for this deployment.
3. On a console the script asks: `Do you have the Workspace ONE Intelligence credentials file for
   '<name>'? (y/N)`, and after a yes for the path (`?` opens a Browse window). The answer serves
   every later row using the same settings name.
4. With no console and neither parameter, the dry run stops with an error naming both parameters.

**Left off** (`-NoIntelligence`, or the answer no) means: the sections using the settings are left
out of the prepared INI, with one warning per section (`[<section>] is left out of the prepared INI:
no credentials file for the Workspace ONE Intelligence settings '<name>' ...; configure it in the
Admin UI after the deployment`). The appliance deploys without Workspace ONE Intelligence, and the
administrator uploads the credentials file and turns the feature on in the Admin UI afterwards. With
`-ImportAfterDeploy` a note adds: the import brings the Intelligence settings of the old appliance
back into the new one, but their credentials read back empty on a new appliance, so the file is
uploaded in the Admin UI all the same.

One case stops the dry run instead. Two of the sections define a compliance check provider
(`[WorkspaceONEIntelligenceRiskScoreEndpointComplianceCheckSettings]` the provider
`Workspace_ONE_Intelligence_Risk_Score`, `[EICEndpointComplianceCheckSettings]` the provider `EIC`),
and the Horizon section may name one of them in `endpointComplianceCheckProvider`. With the section
left out, Horizon would name a provider the new appliance does not hold. What an appliance does
then has not been tried in the lab, so the script does not guess: the row is refused (`[Horizon]
endpointComplianceCheckProvider=<name> names the compliance check provider of [<section>], a section
left out of the prepared INI ...`). Either take the key out of the INI as well and set the provider
in the Admin UI after the deployment, or name the credentials file.

Only the path of the file travels: into the prepared INI and the run's manifest. The script never
opens the file, and nothing of it reaches a log or a state file.

### 11.3 Admin UI users of the INI (`[AdminUserN]`)

An INI may add Admin UI users with the monitoring role: one section `[AdminUser]`, `[AdminUser1]`
to `[AdminUser99]` per user, each with its `name=` (and `enabled=`). Omnissa's module asks for the
password of each user inside the child unless `uagdeploy.ps1 -newAdminUserPwd` gives it. Since
0.11.8 the script does this itself:

- The dry run lists the users of each INI. A name the module refuses (anything but letters,
  digits, `_` and `\`, or longer than 35 characters) is an error; a user named twice in one INI is
  a warning, and the module keeps the first section.
- One password per user name for the whole run: from `-AdminUserSecretName @{ 'monitor1' =
  'uag-monitor1' }`, the name of a SecretManagement secret (a SecureString or a PSCredential), else
  one question on a console, typed twice. With no console, or with `-NoGuide`, the dry run stops on
  a user with no vault secret.
- The module's password policy applies (`adminPasswordPolicyMinLen`, a digit, an upper-case and a
  lower-case letter, one of `!@#$%^&*()`), and a password holding `;` or `:` is refused: the module
  splits the value of `-newAdminUserPwd` on them.
- Each child gets the users of its own INI through an environment variable and the stock
  `-newAdminUserPwd`; the passwords never reach a file, a log or a command line of the script.
  `uagdeploy.ps1` itself writes them, with the rest of the settings JSON, into `<name>.cfg` for
  OVF Tool's `--configFile` (`/tmp/Omnissa` on macOS and Linux, the `Omnissa` folder of the
  roaming application data on Windows) while OVF Tool runs, as it places `--prop:rootPassword` and
  `--prop:adminPassword` on OVF Tool's command line (section 15.1). The script does not change the
  package; it documents this and deletes the `.cfg` after each child.
- The manifest records the names of the secrets read, never a name whose secret was not read.
  Every name prints as `(name hidden)`, the user names stay visible (since 0.11.9;
  `-ShowSecretNames` prints the names).
- A resume asks only while a child is still to run for a row naming the user, and takes the vault
  names of its run back from a run folder restricted to the current user.

A package whose `uagdeploy.ps1` lacks `-newAdminUserPwd` keeps the earlier way: the child asks,
and the plan lists one child prompt per user.

No live deployment has used this yet (`NOT-YET-PROVEN.md`): after the first one, a sign-in as
each user is the check.

## 12. Known behaviors of the appliance and the deployment package

- Every import carrying the OVF network block logs `UAGW00384 General Settings could not be
  modified`: by design, not an error.
- An INI value containing `;` or `#` is quoted by the Admin UI export; the deployment module keeps
  the quotes and the appliance discards the whole configuration at first boot (UAG-14474). The dry
  run refuses such INIs; the `Export` of this script writes the deployable form. Omnissa lists the
  defect as UAG-14474 and as resolved in 26.09.1; the refusal stays on every release (see "UAG
  26.09.1 and this script" below).
- `quiesceMode=true` in the INI is honored at first boot: the appliance comes up quiesced (503 on
  the health URL) by design.
- A same-named VM is replaced by the module without a question (`--powerOffTarget --overwrite`); the
  script looks the name up in vCenter first and refuses it without `-AllowOverwrite`. In a cycle
  (since 0.11.6) a new VM named like an old VM the cycle keeps is refused with the switch too, and
  the switch holds only for a VM which is powered off, in place also for the old VM of the row
  itself (section 6, choice 2). In place the shutdown step asks the guard before it shuts anything
  down (section 9.2). The safe habit is a new name per replacement (section 9.2 has the ways to
  name one).
- OVF Tool is expected to stop a deployment whose `[General] folder` vCenter does not hold (by its
  options; not tried in a lab). Since 0.11.6 the dry run looks for the folder first (section 6,
  choice 3).
- An identity provider whose signing certificate carries CA:TRUE is dropped by the admin SAML
  provider (UAG-14582); an import carrying such metadata carries the lockout to the target. The export
  warns about such metadata; the import keeps the appliance's own copy of the same IdP when the
  appliance holds a repaired one; and since 0.10.2 the script offers a re-wrapped copy where the
  lockout would follow (section 10.1). Omnissa lists the behavior as UAG-14582 and as resolved in
  26.09.1; the rule of the script stops at 26.09.0 since 0.11.17 (section 10.1).
- The deployment module reads the Content Gateway configuration ID as `cgConfigId` only; the REST
  API and the Admin UI JSON call it `cgConfigurationId`. The export of this script writes the module's
  name since 0.7.0; a deployable INI exported by an earlier version with a Content Gateway section
  needs the key renamed before a deploy, or a fresh export.
- The module prompts for the UEM console password once per `[Airwatch*]` section even with the root
  and admin passwords given; the script pre-answers them through the module's `-aw*Pwd` parameters.
  The SNMP v1/v2c community name is prompted for by the 2609 module (the INI key is no longer read on
  the vSphere path).
- The vSphere Automation API (`/api/vcenter/vm`) lists VMs, reads their power state, powers them off
  and on and asks the guest to shut down (VMware Tools; the appliance ships open-vm-tools), but has no
  operation renaming a VM. `-RenameOld` therefore uses the vSphere Web Services API (section 9.8);
  without it the same-name rule of `-InPlace` stands (section 9.2).
- The same API does not tell the vCenter folder above a datacenter, hence `-DatacenterFolder`
  (section 11.1).
- vCenter 6.5 to 6.7 answer the same questions under `/rest` in a slightly different form; the
  script handles both, the older one not yet proven in a lab (section 7.2).
- `uagdeploy.ps1` of 26.09 declares a `-noSSLVerify` switch and hands it to OVF Tool; the script
  passes it by default (section 7.1) and only when the script in use declares it.
- Omnissa's `uagdeploy.ps1` insists on `source`, `target` and `ds`; a network key it does not find
  is simply not handed to OVF Tool. The placement discovery fills the network keys all the same,
  since OVF Tool then has nothing to guess.
- The module stops a deployment whose Workspace ONE Intelligence sections name settings without a
  credentials file, also for a settings section nothing refers to; the dry run settles both first
  (section 11.2).

**A workaround applied on the console does not survive a redeploy.** Some fixes are not a setting
of the appliance. They are a change made on the appliance itself, from its console, as root: a
vendor article supplies a script, and the script edits files of the appliance. Such a change
lives in the files of this one appliance. A replacement is built from its OVA, so it comes up
without the change, however carefully the configuration was exported and imported: `Export` and
`Import` carry settings, and a file edited on the console is not a setting.

The example known when this version was written is Omnissa KB 6001933, "Guidance to address
CVE-2026-114938 in Omnissa Unified Access Gateway (UAG)", last updated 2026-11-19. The article
calls the issue "Java4Shell" and says it is in the OpenJDK runtimes embedded in every UAG release
up to and including 2609. Its workaround is a JVM option, applied by the script attached to the
article, `uag-java4shell-workaround.sh`, run as root on the appliance. The article is the
authority: read it, and look for a newer date, before acting on the points below. They say what
follows for a fleet, from the article and from reading its script. The authors of this tool have
not run the script on an appliance.

**Since 26.09.1 the fix is in the OVA.** The release notes of Unified Access Gateway 26.09.1
(21 November 2026) say: "Updated security patch for OpenJDK package, which addresses
CVE-2026-114938", and point to the advisory OMSA-2026-0003. By these notes an appliance deployed
from the 26.09.1 OVA carries the fix, and the script of the article is for the releases before it.
So a cycle to 26.09.1 ends the workaround for a fleet: each replacement comes up fixed. The
advisory and the article hold the vendor's own words on it; read them before retiring the
workaround from a change process.

- **Every new appliance needs it again, on a release before 26.09.1.** Each appliance a `Deploy`
  or a `Cycle` creates from such an OVA comes up without the workaround. Plan the workaround as a
  step after every replacement, or deploy the OVA carrying the fix.
- **It restarts services.** The script restarts the admin service and the manager of the edge
  services (`esmanager`), so the edge services restart, and sessions through the appliance can
  drop. Do one appliance of a load-balanced pair at a time, and quiesce it first, so the load
  balancer sends it no new sessions (section 1.2 explains quiesce).
- **It keeps no copy of the files it edits.** Take a snapshot of the VM first.
- **It needs a root shell on the appliance.** SSH is off by default on an appliance. Turn it on
  for this work, and off again afterwards.

How to tell it worked, per the article: `/var/log/java4shell-workaround.log` on the appliance
holds no `ERROR` entry, and the intended services are up. `-Mode Verify` of this tool is a good
check of the services afterwards (the seven checks of section 8). It cannot tell whether the
workaround is there, since the REST API of the appliance shows no JVM option. For the same reason
this tool applies no workaround and reports none. What it does since 0.10.4: the retirement
checklist of `-RetireOld` ends with a line saying so, naming the new VM and the article (Step 5).
Since 0.11.1 the line follows the OVA of the row. For an OVA of 26.09.1 or later it says the
script of the article is for the releases before it, and asks only for any other workaround the
old appliance carried.

**UAG 26.09.1 and this script.** What the release notes of 26.09.1 say, and what this script does
about each point:

| In the release notes of 26.09.1 | What the script does |
|---|---|
| The OpenJDK update addressing CVE-2026-114938 | The retirement checklist says so for a row whose OVA is 26.09.1 or later. Check 3 proves the patch level of each new appliance (section 8). |
| UAG-14474, resolved: a deployment from an exported INI could fail on extra quotation marks in `securityHeaders` and other values holding `;` or `#` | The dry run still refuses a quoted value, on every release. The notes do not say where the fix sits (the Admin UI export, the deployment module or the first boot), and no deployment with quotes has been proven with this script. The `Export` of this script writes such values without quotes. |
| UAG-14582, resolved: the admin SAML sign-in failed when every signing certificate of the IdP metadata is marked CA:TRUE | Since 0.11.17 nothing is re-wrapped or refused for 26.09.1 and later; the dry run gives one warning per row, since a fresh deployment with such metadata is not yet proven in the lab (section 10.1). |
| UAG-14659, a known issue of 26.09 not among the resolved ones: a forwarding rule for TCP 443 added during deployment is not applied | Nothing. The script does not judge forwarding rules: check such a rule by hand after a deployment. |

**A patch release is a cycle like any other.** Name its OVA with `-OvaPath`, or in the INI, and
run Step 5. Afterwards one read-only command shows where the fleet stands:

```powershell
./UAG-Automated-Deploy.ps1 -Mode Verify -Workbook ./uags.xlsx -IniFolder ./ini `
    -ExpectRelease 26.09.1 -InService
```

Check 3 passes for an appliance reporting `26.09.1` and fails for one still on `26.09.0`. With
`-ExpectRelease` the release named there is the one compared, whatever OVA an INI names.
`-InService` expects each appliance in service: without it an INI with `quiesceMode=true` makes
checks 5 and 6 fail for an appliance which serves, as it should after its cycle (section 8).

## 13. Troubleshooting

**Start with `summary.txt`.** After a run which did not end well, open `summary.txt` in the run
folder first (Step 6). It says in plain words what ran, where each row stands, what failed, which
file to open and the command to resume. The last section on the console, `What failed`, says the
same. When asking a colleague or the authors for help, attach `summary.txt`; it holds no password,
but read it first, since it names the appliances and the vCenter user. `console.log` in the same
folder holds the whole console text of the run, for the lines scrolled away.

The lines are grouped by where they appear. A `[warn]` line never stops a run. `Validation failed:` and
`Pre-deployment checks failed:` stop a `Deploy` or `Cycle` before anything is created; the lines under
them name each finding. `[FAILED]` on a row stops the row, and the next row runs.

Since 0.10.3 a warning of the dry run is printed under a heading naming the rows it holds for (`All
4 rows (...)`, or one or more names), without the `row <n> [<name>]:` or `[<ini>]` it started with
before; an error keeps this start, and `errors.log` keeps one line per row with it. The tables below
quote each warning by its text.

### 13.1 Setup and the console

| What the console says, or what happens | Meaning and action |
|---|---|
| `Invoke-Pester: The term 'Invoke-Pester' is not recognized` | Pester is not installed. Only the offline tests of a clone need it (section 3.4): `Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser -Force -SkipPublisherCheck`, then run the tests again. |
| `differs: <file>` from the check of section 3.4 | The file is not the one the list names: a download cut short, or a file changed since. Get the package again. No line at all is no proof of where the copy comes from (section 15.6). |
| `pwsh: command not found` | PowerShell 7 is not installed or not on the path. Install it (section 2.1); `powershell.exe` (Windows PowerShell 5.1) does not run this script. |
| The script will not start on Windows (`not digitally signed`, `running scripts is disabled`) | Unblock the files (`Get-ChildItem -Recurse` \| `Unblock-File`) or set the execution policy for the user (`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`). |
| `The ImportExcel module is not installed` | Install it (section 3.3) or pass a `.csv` with the same header. |
| `ImportExcel Module Cannot Autosize ... brew install mono-libgdiplus` | A warning of the ImportExcel module on macOS when it writes a workbook; harmless for this script, which only reads. |
| `[ignored] -<switch>: a <Mode> switch.` | The switch belongs to another mode and had no effect. Not an error. |
| `row <n> [<name>]: Enabled '<value>' ...` stops the run | An `Enabled` cell holds a value other than Y, Yes, True, 1, N, No, False, 0 or blank. Fix the cell; nothing ran. |
| A prompt `vCenter <host> (the placement discovery, the VM-name lookup, the launch copy and check 1)`, then `User name` and `Password for user ...`, during a dry run | The dry run of `Deploy` and `Cycle` reads the placement of the VM being replaced and looks every VM name up in vCenter, so it needs the vCenter credential even without `-Apply`. Pass `-VCenterCredential $vc` (after `$vc = Get-Credential`) to answer once per session, or `-NoVCenterCheck` for an ESXi host without the API. |
| The run sits at a blinking cursor | A prompt waits in a child window or in the console (a UEM password, an SNMP community, a PFX password the dry run listed), a question of the guided run waits in the console (bold purple; in an in-place cycle the question before a hard power-off, section 9.9; after a browser sign-in nobody finished, `Open the browser login for <host> again? (yes/no)`, which gives up by itself after 10 minutes, section 7.5), or a browser login waits. Look for the prompt: a child window is titled `uagdeploy <VmName> (<label>): answer this window's prompts here`, and a `running:` line of the console says `a window waiting on a prompt shows no progress`. Ctrl+C stops the run and `-Resume` continues it. |
| The script asks questions where an earlier version stopped with an error, or starts asking when run without parameters | The guided input of 0.10.0 (section 3.6). Answer, or run with `-NoGuide` for the earlier behavior: a missing value is then an error naming its parameter. |
| `To repeat this run without questions:` followed by a command line | Not an error. The guided run printed itself as one command line, for the next time. A note below it names any parameter left out because it holds a credential or a table. |
| `With the answers of the dry run (-OvaPath, -VCenter), the same run without questions:` (or `..., the same run; it still asks for ...:`) | Not an error. The walk prints its line again after the dry run, with the answers which have a parameter (section 3.6). The notes below it say what a repeat still asks, for example `-OvaPath is not in the line: the OVA answered serves only the rows without a source of their own ...`. |
| `[note] No Browse window: <reason>. Type the path instead.` | `?` was typed at a path question and no file dialog could open: a session without a desktop (SSH, a server; on macOS every SSH session, since the window would open on the screen of the Mac itself), `zenity` not installed on Linux, or the dialog failed. A dialog left open for two minutes is closed the same way. The question is still open: type or paste the path. |
| `Not found: <path>`, `'<path>' is a folder; a file is asked for here.`, `A path is needed here.` or `A URL is not accepted here; type the path of a file.` under a path question | The answer cannot be used, and the question repeats. Check the path; a path with spaces needs no quotes here. |
| `Type a number from 1 to <n>, or press Enter for <d>.`, `Type y or n; ...`, `Type the whole word: yes or no.` | The answer was not one of the choices; the question repeats. A `(yes/no)` question takes the whole word only. |
| `No mode: pass -Mode Export, Verify, Import, Deploy or Cycle, or -Resume <run folder>.`, `No workbook: pass -Workbook <file>.` or `No deployment script: pass -UagDeployScript <path to uagdeploy.ps1>.` | The run has no console (a scheduler, redirected input) or `-NoGuide` was given, so nothing was asked. Add the parameter the line names. |
| `No answer to '<question>': the input ended before an answer arrived (no console to ask at).`, or `... no usable answer after 20 attempts.` (also `No choice made for ...`, `No path for ...`, `No rows chosen: ...`) | A question got no usable answer: the input was closed or redirected, or twenty answers in a row could not be used. Run in a console, or pass the parameter the question stands for (the table of section 3.6). |
| `[note] No answer to this question (...); it is taken as no.` | A `(yes/no)` question got no usable answer, so nothing was confirmed: the run ended as a dry run, or the hard power-off was declined. |
| `[ignored] -Guide: this session has no console to ask at; a missing value is an error.` (or `-NoGuide was given and wins`, or `a resumed run takes its values from its run folder`) | `-Guide` had no effect in this run; the reason is in the line. Not an error. |
| `[ignored] -Credential, -SecretName: Deploy verifies with the admin password of the deploy.` | `Deploy` signs in to the new appliances with the admin password it sets, so the local admin credential of the old ones has no use there. Not an error. |
| `No row with an Fqdn in '<workbook>' (sheet 'UAGs'). Nothing to do.` | The workbook has no filled row under a header the script knows: an empty sheet, the wrong sheet (`-WorksheetName`), or other headers. The exit code is 2. |
| `row <n> [<Name>]: Fqdn is blank` | Since 0.11.22 also for a row with a blank `IniFile` (before, such a row was left out without a word). Fill the `Fqdn` cell, or delete the line. |
| `row <n> [<a>]: Name '<a>' and Name '<b>' (row <m>) give one file name ('<key>'), under which the run keeps the state and the files of a row; rename one of them` | Since 0.11.22. The characters a file name cannot hold become `_`, so `uag/1` and `uag_1` are one file name. The two rows would share a state file and an export folder. Rename one of the two in the `Name` column. |
| `the workbook holds letters which cannot be read (row <n>, column <name>): the file is not saved as UTF-8. Save it in Excel as 'CSV UTF-8 (Comma delimited)', or use an .xlsx, before the names are used` | Since 0.11.22. The plain "CSV" type of Excel on Windows writes the code page of the computer. Save the file again as the line says (section 4). |
| `no output folder: the default is a folder in the home folder of the user, and this session has none (HOME is not set). Give -OutputRoot <folder>. Nothing was done.` | Since 0.11.22. A scheduler or a service account with no home folder. Give `-OutputRoot` a full path. |
| `-AuditLog: the folder <folder> cannot be created (<why>). Give a path this user may write. Nothing was done.` (also for `-ErrorLog`), or `-OutputRoot: the run folder <folder> cannot be written (<why>). ...` | Since 0.11.22. The path is on a drive which is not there, or the user may not write to it. Correct the path of the parameter the line names. |
| `[warn] -Only '<name>' names no row of the workbook (compared with Name, Fqdn, IniFile and the IniFile name without its extension, case-insensitive); nothing runs for it` | A typing error in `-Only`, usually. The other names run. |
| `[note] the run folder <path> is on a network share (a UNC path or a mapped drive) and is not restricted to the current user: ...` | The run folder lies on a file share, whose own permissions decide who reads it. The launch copies of the vCenter password go into a private folder under the temporary folder of this machine instead (section 15.1). Prefer a local `-OutputRoot`, or a share only the administrators can read. |
| `[resume] from the run, not given again: <names>` | Not an error. `-Resume` took these parameters from the run's manifest (Step 6). Since 0.11.6 the list can name the sheet (`-WorksheetName`), the output folder (`-OutputRoot`), `-AllowNewest` and the names of the vault secrets (`-SecretName`, `-RootSecretName`, `-AdminSecretName`): a name only, never a secret. A vault name comes back only from a run folder restricted to the current user; from any other, the note of the next line takes its place. |
| `[note] the run folder is not restricted to the current user (it is on a share or is a link, another account has access to it, or its permissions could not be read), so the name of the vault secret its manifest records is not taken back: whoever can write a run folder could name another secret of this vault in it. Give -SecretName again on this resume to read the secret; else the resume asks on a console for what its rows need, and stops where nobody can be asked` (for several names `the names of the vault secrets ... are not taken back ... Give -RootSecretName, -AdminSecretName again on this resume to read the secrets; ...`) | Not an error (0.11.6). The run folder of the resume is on a share, was given as a link, belongs to another user, is open to a group or to others, or its permissions could not be read, so the vault names of its manifest are not trusted: anybody able to write the folder could have put another name there. The resume goes on as with no vault: on a console it asks for what its rows still need; with nobody to ask it stops with the error of the password or the credential. Give the vault parameter the note names again on the resume, or resume from a run folder on a local disk which only the account of the run can open. A live resume on macOS or Windows from such a folder has not been seen yet. |
| `[warn] the run folder is not restricted to the current user (...): whoever can write it decides what this resume deploys and where its passwords go (the prepared INIs, the OVA, the vCenter Server). Continue only when every account with access to the folder is trusted, and keep run folders on a local disk of this computer` (other words for `Import`, `Export` and `Verify`), on a console with `Its manifest names, for this resume:`, a list of values and `Take these values back? (yes/no)` | Since 0.11.22. The script does not trust the programs and places of such a manifest unasked: they decide which programs run and where the passwords go. Read each value. The whole word `yes` takes them; anything else leaves them out. The lasting answer is a run folder on a local disk (Step 6). |
| `[note] the values the manifest of this run folder records for -UagDeployScript, ... are not taken back. Give -UagDeployScript, ... again on this resume where the run needs them` | Since 0.11.22: the answer to the question was not `yes`, or nobody could be asked (no console, or `-NoGuide`). Give the parameters again on the resume. |
| `the state file '<path>' is empty: the script cannot tell where '<Name>' stands. Check the appliance and its VMs by hand; put the file back from a copy, or start a new run for this row` | Since 0.11.22 (before, the row read as not started, and could have been deployed a second time). A full disk or a power cut left a file of zero bytes. Look at the row's VMs in vCenter and at its appliance first; then one of the two ways the line names. |
| `-Resume: -ExpectRelease 26.09.1 (the run was started without it) contradicts the run being resumed, whose switches decide what its appliances are judged against. ...` (also for `-InService`) | Since 0.11.22, in `Verify`. The rows verified earlier in the run were judged another way. Leave the parameter out, or start a new `Verify`. |
| `-WorksheetName '<sheet given>' is not the sheet of the run being resumed ('<sheet of the run>'). A resume reads the rows of its own sheet: leave -WorksheetName out, or start a new run. Nothing was done.` | 0.11.6: the resume was given another sheet than its run read, and the rows of another sheet are not the rows of the run. Leave `-WorksheetName` out (the sheet of the run comes back by itself), or start a new run for the other sheet. Sheet names compare without regard to letter case. A run folder written before 0.11.6 records no sheet, so nothing is compared there; a row its run never had is left out with the note of the next line. |
| `[note] row <n> [<name>] is not part of the run being resumed and is left out: a resume continues the rows its run started with (<names>). Start a new run for it.` (for several rows `row <n> [<a>], row <m> [<b>] are not part of the run being resumed and are left out: ... Start a new run for them.`) | Not an error (0.11.6). A resume continues the rows of its own run and no other. The rows named are selected now and were never part of the run: a row added to the workbook since, or a row with a blank `Environment` cell, which `-Environment Default` selects since 0.11.6. Nothing was written for them, and the run goes on with its own rows. Start a new run for the rows left out. In an `Import` a row with no export file in the source is not left out: its run reported it as `SKIPPED`, and the resume reports it so again (Step 6). |
| `[note] -VCenterCredential with -NoVCenterCheck: the script makes no vCenter call (no VM-name lookup, no placement, no check 1); the credential serves only the children still to run, through the launch copy of each INI whose target carries no vCenter password.` | Not an error (0.11.6). Under `-NoVCenterCheck` a `Deploy` or a `Cycle` uses the credential for one thing: the password OVF Tool logs in with, for each deployment still to run. A resume with no deployment left has no use for it, and asks for none. Up to 0.11.5 the line read `[ignored] -VCenterCredential: ...`, though the credential reached the launch copy all the same. `Verify` keeps its `[ignored]` line: it makes no other use of the credential. |
| `[ignored] -VCenterCredential: -NoVCenterCheck makes no vCenter call, and -OvfToolPrompts leaves the vCenter password to ovftool.` | With both switches nothing uses the credential: the script calls no vCenter, and OVF Tool asks for its password in this console. Not an error. |
| `[ignored] -VCenter: -NoPlacementDiscovery reads no placement from vCenter.` (or `-DatacenterFolder`) | `-VCenter` and `-DatacenterFolder` serve the placement discovery, which the switch turns off (section 11.1). Not an error. Up to 0.11.5 the line ended `fills no vSphere key.` |
| `[ignored] -CutoverWaitSeconds: -StayQuiesced puts no appliance into service.` | A `Deploy` with `-StayQuiesced` has no way into service, which is what the window times (0.11.6). Not an error. |
| `[ignored] -CutoverWaitSeconds: without -IntoService no appliance is put into service in this run (<why>, so the one question of an apply is not asked).` in the plan of a `Deploy` | Not an error (0.11.6). The window times the way into service, and this run has none: neither `-IntoService` nor `-StayQuiesced` was given, and the one question of an apply will not be asked. `<why>` says why not: `-NoGuide asks nothing`, `this session has no console to ask at`, or `no selected row boots quiesced and is still out of service`. Add `-IntoService` when the appliances are to go into service (Step 3). |
| `[note] -AllowOverwrite: without the vCenter lookup every same-named VM is replaced anyway; a cycle still refuses a replacement under a name the workbook gives a VM of any row: its VmName, else its Name, and the name of its deployment (a filled NewName, else name= of its INI), with the switch or without it.` | `-AllowOverwrite` with `-NoVCenterCheck`: no name is looked up, so OVF Tool replaces any VM of a new name. A cycle still refuses every name the workbook gives a VM, as the workbook writes it, for rows enabled or not (since 0.11.6), so the `VmName`, `NewName` and `name=` values hold the names vCenter shows. |
| `row <n> [<name>]: Environment blank (read as Default) not in -Environment` under `Rows left out by the filters` | The row's `Environment` cell is blank, which reads `Default` (since 0.11.6 for the filter too), and `-Environment` does not list `Default`. Add `Default` to `-Environment`, or fill the cell. |
| `The INI warnings of <n> row(s) deployed earlier in this run are not repeated (<names>): each INI was judged before its deployment.` | Not an error. Since 0.10.5 a resume of `Deploy` or `Cycle` prints the warnings of an INI only while its deployment is still to come. The rows named are deployed already, so their warnings are left out, on the console and in `errors.log`. To read them again, open `console.log` or `errors.log` of the run folder: they stand where the row was deployed. An error of such an INI is still printed and still stops the resume (Step 6). |
| A resume of a run started with 0.10.4 opens a new browser for every sign-in and asks for the password each time | Intended. In 0.10.4 one browser for the run was the default and its manifest recorded no switch for it; since 0.10.5 the default is a browser per sign-in. Give `-SharedBrowserProfile` on the resume to keep one browser for the rest of the run (Step 6). |
| `-Resume: -InPlace (the run was started without it) contradicts the run being resumed, whose switches decide how its appliances are replaced. ... Nothing was done.` (also for `-RenameOld`, `-ManualCutover`, `-ImportAfterDeploy`, or `-InPlace:$false`; in a resume of an `Export`, since 0.11.6, for `-Redact`, `-AdminUIINI` or `-NoIni`: `... contradicts the run being resumed, whose switches decide what the exports of its rows hold. ...`) | The resume gave a switch with the other value than its run. Leave the switch out (the run's value comes back), or start a new run. The three switches of an export stay as the run began, since a later `Deploy` reads the manifest to judge whether the exports of the run folder are fit to deploy from. |
| `-Resume: -NoVCenterCheck (the run was started without it, and a resume of this run folder needs the vCenter lookup to protect the VMs it kept for <rows>) contradicts the run being resumed, whose switches decide how its appliances are replaced. Leave the switch out (the run's value comes back from its manifest), or start a new run. Nothing was done.` | 0.11.7, a resume of a `Cycle`: the run was started with the vCenter lookup and kept VMs of a new name in other folders for the rows named. Without the lookup nothing would keep OVF Tool off them, so the switch is refused. Leave it out, or start a new run. |
| `row <n> [<Name>]: the VM name of the replacement of this row changed since the run launched it: it was '<was>' (<where it was read>) and is '<now>' now. A resume continues the replacement its run deployed, and finds it by this name. Put the name back (the NewName column, or name= of the INI), or start a new run`, then `ERROR: <n> validation error(s). Nothing was done.` | 0.11.6: the `NewName` cell of the row, or the `name=` of its INI, changed after the run launched the child of the row (a row done already included), and the run folder holds no prepared INI for the row (a row with one deploys the name of the copy, and a changed cell draws a warning instead, section 13.3). The resume would look for the replacement under the new name, miss it, and in place power the old VM on beside it. `<where it was read>` names the record, for example `the child record of its state file` or `its transcript under deploy/<Name>/`. Put the name back as the line says, or start a new run. A row whose child could not even be started is not judged. |
| `-Workbook <path> is not the workbook of the run being resumed (<path>), and its content differs. ... Nothing was done.` | A resume reads the rows of its own workbook. Leave `-Workbook` out, or start a new run. The same content at another path is only a note (`[note] -Workbook: another path with the content of the run's workbook ...`). |
| `Validation failed:`, then `row <n> [<name>]: Fqdn <fqdn> is not the appliance of this row in the run being resumed (...)` or `-Only <name>: names no row of the run being resumed (its rows: ...)`, then `<n> validation error(s) against the run being resumed. Nothing was done.` | The workbook row now names another appliance than the one the run started with, or `-Only` names a row the run never had. Put the `Fqdn` back, or start a new run for another row. In an `Import`, `-Only` may also name a row the run reported as `SKIPPED` for want of an export file, as long as the selection of the run selected it (since 0.11.6). |
| `the Workspace ONE Intelligence credentials files recorded in the manifest of the run being resumed (<run folder>/manifest.json) cannot be used: ...` | A credentials file the run recorded was moved or deleted. Put it back where the run found it, or pass `-IntelligenceCredentials` (or `-NoIntelligence`) on the resume (section 11.2). |
| `-OvaPath '<value>': a file or an http(s) URL is accepted, no other locator.`, `-OvaPath: Not found: <path>` or `-OvaPath: the URL carries a user name or a password before its host. ...` | `-OvaPath` is checked before any row is read. Give an existing file or a plain `http://` or `https://` URL; a URL with a user name or a password in it would end up in the run folder and is refused, in every mode and without being printed. |
| `-VCenter '<value>' is not a host name or host:port (for example vc.example or vc.example:443).` (a value with a colon is not repeated) | `-VCenter` takes the name of the vCenter Server, with a port only when it is not 443. A scheme and a path written by habit (`https://vc.example/ui`) are taken off, and the run keeps `host[:port]`. |
| `-VCenter carries a user name or a password before its host (the value is not repeated here). Give the host name alone, or host:port: ...` | The value held an `@`: a pasted `vi://` locator, or `user:password@host`. It is refused in every mode and never printed, because the value is written to the manifest of the run and echoed by a guided run. Give the host alone; the credential belongs in `-VCenterCredential` or its prompt. |
| A table is printed as blocks of `Heading : value` lines, one block per row | The console window is narrower than the table (the `Cycle plan` table needs about 100 columns), so the table is printed in its stacked form. Nothing is missing. Widen the window and run the dry run again to get the table form. |
| No progress bar of PowerShell appears (for example while files are removed) | Intended since 0.10.3: the script turns PowerShell's own progress bars off for the run, since they left stale lines on the console. OVF Tool's progress lines still update in place. |
| `the settings file <path> holds the unknown key '<key>'` | The settings file (section 3.7) holds a key the script does not know, a switch among them. Remove the key, or pass `-NoSettingsFile`. |
| `the settings file <path> holds the key '<key>', which names a password, a secret, a token or a credential (its value is not shown)` | A settings file holds no secret. Remove the key; name the vault secret under `SecretName`, `RootSecretName`, `AdminSecretName` or `AdminUserSecretName` instead. |
| `the settings file <path> gives '<key>' a value of the wrong kind` or `... a value the parameter refuses` | A text where a number belongs, a number outside the range of the parameter, `true` or `false`. Correct the value. |
| `Defaults from <file>` followed by `<key> = <value>` lines | Not an error. The values the settings file gave this run; a parameter given on the command line is not listed. |
| `-Pick needs a console to pick the rows at` | `-Pick` was given with no console, or with `-NoGuide`. Name the rows with `-Only` instead. |
| `[note] the grid of -Pick needs the module Microsoft.PowerShell.ConsoleGuiTools (...)` | Not an error. The rows are listed in the console; install the module for the grid (section 4.6). |
| `-Pick: no row picked. Nothing to do.` (exit code 2) | Enter was pressed at the list, or the grid closed with no row marked. Run again. |

### 13.2 Authentication

| What the console says, or what happens | Meaning and action |
|---|---|
| `Opening browser for SAML authentication...`, `Admin page detected. Verifying and extracting API token...`, `Session cookie auth confirmed ... proceeding without JWT.` | The browser login's own progress lines. Sign in at the identity provider when the sign-in opens; the last line means the session cookies were taken, and the sign-in closes: by default its whole browser, with `-SharedBrowserProfile` its tab. In the second case the window itself stays open until the run ends, and a later sign-in usually passes with nothing to type (section 7.5). |
| `<name> refuses the cookies of <lead>: one browser login per appliance for the rest of the group` | Expected. An appliance's session cookies are its own, so the first member's cookies open no other appliance; one sign-in follows per appliance. By default each opens a browser of its own and asks for the password; with `-SharedBrowserProfile` each opens as a tab of the one browser window of the run and usually passes by itself (section 7.5). Not an error: sign in where a window asks. |
| `[<group>] certificate checks are off (-SkipCertificateCheck): the session cookies of one appliance are never sent to another; one browser login per appliance` | Expected under `-SkipCertificateCheck`: without a certificate check any host answering at the next name would receive the cookies, so they are not tried there. One sign-in per appliance: by default each a browser of its own, with `-SharedBrowserProfile` each a tab of the one browser window of the run. |
| `<name>: the browser login failed (Cannot connect to '<host>' on port 9443 ...)` during the SAML login | The appliance did not answer on its admin port. The row is `FAILED`; the rest of the fleet runs. Power the appliance on or fix the `Fqdn`, then `-Resume` the run folder. No question is asked for this kind of failure. |
| `the JWT login was redirected: the appliance sends the local admin to its SAML login page, so admin SAML is on: set AuthMode SAML for this row in the workbook. REDIRECT: ...`, or `HTTP 401` on a JWT or Basic row | The appliance's admin SAML is on and the local admin is disabled. Set the row's `AuthMode` to `SAML`, or re-enable password login on the appliance (`adminpwd -e true` on its console). |
| `the body ... is not the settings aggregate` | The answer was a login page or another resource: wrong port, a redirect, a proxy in the path. Check `Fqdn` and `Port`; the management name must be in the allowed host header list. |
| `the SAML login for <host> needs a console and a browser` | SAML rows need an interactive run on a machine with a supported browser. Not a scheduler job. |
| `the SAML session of <host> expired and a parallel worker cannot open a browser` | An `Export` or `Verify` with `-ThrottleLimit` above 1. Run again with `-ThrottleLimit 1` so the browser login can happen in this process. A cycle never prints it: its exports run in this process, and the browser opens again on its own. |
| `confirmation phrase needs a console` | An unattended run with `-Apply` needs `-Force`. |
| `This run names <n> vCenter servers without a credential of their own (...): each is asked for before a login to it.`, then `vCenter <host>: use the credential of '<user>' here? (yes/no):` | Not an error. The INIs of the run name several vCenter Servers, and one credential is never sent to all of them unasked. Type `yes` to use the credential shown at this server, or `no` to enter another one for it (section 7.4). |
| `ERROR: <n> vCenter servers (<hosts>) would receive the one credential of '<user>'. Name each in -VCenterCredentialByHost @{ ... } ... Nothing was sent to any vCenter.` | The same rule with nobody to ask: no console, or `-NoGuide`. Check each host is one of the organization's vCenter Servers, then name each in `-VCenterCredentialByHost`, or run on a console (section 7.4). A dry run stops the same way. |
| `vCenter <host> was not among the vCenter servers named before the first login; the credential of '<user>' is in use for <hosts>.` | The run met a vCenter Server it had not listed at its start. On a console the question follows; with nobody to ask the step stops with `vCenter <host> would receive the one credential of '<user>', in use for <hosts> already. ... Nothing was sent to vCenter <host>.` Name the server in the table. |
| `No vCenter credential entered for <host>. Nothing was sent to any vCenter.` | The credential prompt was left empty. Start the run again and enter the credential, or give `-VCenterCredentialByHost`. |
| `-VCenterCredentialByHost: key <n> carries a user name or a password before its host (the value is not repeated here). ...`, `... holds a scheme or a path ...`, `... is not a host name or host:port ...`, `... the value for '<host>' is not a credential ...` or `-VCenterCredentialByHost names '<host>' more than once.` | The table is not written as the script reads it. A key is a host name or `host:port`, nothing else; a value is a credential as `Get-Credential` returns one; each server appears once (section 7.4). |
| `[note] -VCenterCredentialByHost: '<key>' is none of the vCenter servers the selected rows name; its entry is used only when the run meets this server.` | Usually a typing error in the key. The real server would then take the other credential, or bring the question. Compare the key with the host in the INI's `target=`. |
| `no vCenter credential for <host> in this run (-VCenterCredential, or -VCenterCredentialByHost)` inside a step's failure | The step needed a login to a vCenter Server for which the run holds no credential. Give one of the two parameters on the `-Resume`. |
| `Sign-ins of block <k>  (<n> SAML rows, right before the exports of the block)`, then a browser window | Not an error. Since 0.10.3 a cycle asks for the browser sign-ins of each block at the start of the block. Sign in at the identity provider; somebody is at the console at the start of every block with such rows (Step 5). |
| `[<group>] the session of <name>, held since an earlier block, is tried first` | Not an error. An identity-provider group already has a session from an earlier block of this cycle; it is tried before a browser opens. A refusal means one browser window for this appliance. |
| A cycle does not ask for the UAG local admin | Intended since 0.10.3 when no selected row with `AuthMode JWT` or `Basic` still has a step on its old appliance, for example when every row uses `AuthMode SAML`. An unattended caller which piped an answer for this prompt removes it. |
| A resumed `Export`, `Verify` or `Import` does not ask for the UAG local admin | Intended since 0.11.6 when no row with `AuthMode JWT` or `Basic` is still to do: the credential is asked for, or read from its vault secret, only where a row needs it. A `-Credential` given is taken as before. |
| A resumed `Deploy` or `Cycle` with `-NoVCenterCheck` does not ask for the vCenter credential | Intended since 0.11.6 when no deployment is left: under the switch the script makes no vCenter call, so the credential serves only the launch copies of the deployments still to run (Step 6, "What a resume asks for"). A `-VCenterCredential` given all the same is still judged by the rule on several vCenter Servers (section 7.4): with two or more servers in the rows, the question per server comes, or, with no console or with `-NoGuide`, the stop. Leave the parameter out of such a resume. Under the switch a child the stopped run left is judged from its transcript alone, whatever credential is given (since 0.11.6). |
| `ERROR: A resume takes a vCenter credential while a row is not done, for the script's own checks of the VMs where a step left has one (vCenter <host>; rows not done: <names>; no deployment is left for these rows). Pass -VCenterCredential (or -VCenterCredentialByHost for a run naming several vCenter servers). Nothing was done.` (on a console, the credential question answered with nothing: `No vCenter credential entered. Nothing was done.`) | 0.11.6: a resume of `Deploy` or `Cycle` without `-NoVCenterCheck` has rows not done and no deployment left, and nobody can be asked for the vCenter credential (no console, or `-NoGuide`). The script keeps the credential for its own checks of the VMs while a row is not done. Nothing was done. Pass `-VCenterCredential` on the resume, or resume on a console. While a deployment is still to run the error names OVF Tool, as before: `The vCenter password is needed for ovftool: ... Nothing was deployed.` |
| `ERROR: -RootSecretName: The secret (name hidden) was not found.` (the parameter of the secret first, `-SecretName`, `-RootSecretName`, `-AdminSecretName`, or `-AdminUserSecretName (user '<user>')`; or another error of the vault, with the name as `(name hidden)`) | Since 0.11.9 the name of a vault secret is hidden in every line and record of the run, in the text of the vault too; 0.11.6 to 0.11.8 printed `The secret ******** was not found.` for a name of the command line the vault could not read. The vault does not hold the secret the name given to this parameter names, or cannot be read here. Check the name in the vault (`Get-SecretInfo`); `-ShowSecretNames` does not print it, since a name the vault could not read may be a password typed into the parameter by mistake, in which case change the password. |
| `(name hidden)` in place of the name of a vault secret (the note of a resume, `summary.txt`, `Defaults from <file>`, a note on a secret this computer cannot read) | Not an error (0.11.9): the names of vault secrets are hidden by default; `manifest.json` keeps them. `-ShowSecretNames` prints a name once the vault has read its secret, in single quotes. |
| `Not in the line above, because the names of vault secrets are hidden (-ShowSecretNames prints a name once the vault has read its secret): <parameters>. Pass each again with its name.` | Not an error (0.11.9): the command line of a guided run leaves a vault name given out. Pass the parameter again. With `-ShowSecretNames` the line prints a name as the argument itself once the vault has read its secret. |
| `[note] the run folder is not restricted to the current user, so -ShowSecretNames of its manifest is not taken back: the names of the vault secrets stay hidden. Give -ShowSecretNames again on this resume to print them` | Not an error (0.11.9): the run folder is on a share, is a link, or another account can reach it, so its manifest is not trusted to turn the names on. Give the switch again, or restrict the folder. |
| `ERROR: -AdminUserSecretName takes a table, @{ '<user>' = '<secret name>' }; the value given is not one (it is not shown). Nothing was done.` | 0.11.9: a text or a number was given in place of the table. Give `@{ 'alice' = '<secret name>' }`; when a password was typed there by mistake, change it. |
| `To repeat this run (-Pick asks for the rows again):` | Not an error (0.11.9): the heading over the command line of a guided run whose rows were chosen at the rows question and which carries `-Pick`; a repeat asks for the rows again. |
| `The line above has -Pick in place of -Only <names>: -Only matches a row by its Name, Fqdn, IniFile or the name of its IniFile, and would also select <rows> (a row sharing the INI of a row chosen). This run takes exactly the rows chosen; a repeat with -Pick asks for them again.` | Not an error (0.11.9): the rows chosen at the rows question run alone; `-Only` with their names would also select the rows named. Nothing to do. |
| `... this run holds no UAG local admin credential (pass -Credential or -SecretName)` inside a step's failure | A row with `AuthMode JWT` or `Basic` reached a login on its old appliance in a run which had no reason to ask for the local admin at its start (not expected). Pass `-Credential` on the `-Resume`. |
| `ERROR: <n> row(s) use AuthMode SAML: the browser login needs a console; run the script interactively, or set those rows to JWT with the local admin enabled` | The run has no console (a scheduler, redirected input) and a selected row needs a browser sign-in. A cycle stops with this before its first block: nothing was exported or shut down. Run on a console. A row with `AuthMode` JWT or Basic whose INI turns admin SAML on is not counted here: its old appliance needs no browser, and it gets the warning of the next line instead. |
| `[warn] with no console the replacement of <Name> stops after its deployment, at its verification: its INI turns admin SAML on, so the run signs in to it through a browser, at a console. A -Resume of the run at a console signs in and finishes it. The run is not refused: a row stopped so stops the run at the end of its block unless -ContinueOnError` under `Sign-ins` (in place with `; in place its old VM is shut down by then` before the first full stop, and ending `the row then reads action needed, which stops the run at the end of its block even with -ContinueOnError`; for several rows `the replacements of <names> stop after their deployment, at their verification: each INI turns admin SAML on, ...`; on a resume the stop is the step the row continues at, for example `stops at its second verification`) | 0.11.6: a cycle with no console and a row signed in to with the local admin whose replacement's INI turns admin SAML on. The run is not refused: the administrator chose to start it this way. The line is in `console.log` and `errors.log` too. Each such row stops at the step the line names: side by side the old appliance keeps serving, in place its addresses are out of service (or served, unverified, by a replacement which boots in service). A row stopped so stops the run at the end of its block unless `-ContinueOnError`; in place, a row stopped at its first verification reads `action needed` and stops the run there with the switch too. `-Resume <run folder> -Apply` at a console signs in and finishes the rows. To avoid the stop, run the cycle at a console. The line names the rows of the first block holding such a row; the rows of later blocks follow in one closing sentence, `. The same sign-in waits for <Name> in a later block, which the run does not reach while a row before it stops the run` (for several rows `... waits for <A, B> in later blocks, which the run does not reach while a row before them stops the run`): their old appliances are not touched while the first such row stops the run. A resumed row with `AuthMode SAML` past its export is counted here too (since 0.11.6). |
| `vCenter credential captured once, for the script's own vCenter calls; ovftool asks for the vCenter password in this console (-OvfToolPrompts).` under `Credentials` | Not an error (0.11.6). With `-OvfToolPrompts` no launch copy carries the vCenter password: the credential serves the script's own vCenter calls, and OVF Tool asks for its password in the console of each child. Up to 0.11.5 the line said the password reached OVF Tool through a launch copy. |
| `[FAILED] verification of <vm>: SAML authentication was not completed within 5 minutes. ...` | The browser sign-in on the new appliance was not finished in time, and nobody asked for it again: since 0.10.4 this line follows a `no` at the question of the next row, 10 minutes with no key at this question (since 0.10.5; the row after it), a run with `-NoGuide`, or the tenth opening of one sign-in. In place the row then reads `[action needed]`: the replacement is powered on, the old VM is off, and nothing more is changed. `-Resume` runs the verification again; be at the console for the sign-in. |
| A bell every minute, and `[waiting] the browser login for <host> was not finished in time. Type yes to open it again, or no, then press Enter. With no key within 10 minute(s) the sign-in is not opened again and its failure stands (-SignInAnswerMinutes; 0 waits with no limit). ...`, and below it `Open the browser login for <host> again? (yes/no)` (in a window too narrow for this line the words `(the question shows at the first key)` stand in the first line, and the question appears at the first key) | Not an error yet. A browser sign-in was open for 5 minutes and nobody finished it. The run waits here for the first key of the answer: 10 minutes, unless `-SignInAnswerMinutes` says otherwise. The row is not changed meanwhile; a deployment of the same block still running in its window is judged when it ends. Type `yes` (the whole word) and press Enter: the sign-in opens again; sign in, and the row goes on. Type `no`: the row fails as in the row above. In place, when the sign-in is the one on a new appliance, the old appliance of the row is off while the question waits. With `-SignInAnswerMinutes 0` the line names no time, and the question waits with no limit. |
| `[note] no answer within <n> minute(s): the browser login for <host> is not opened again, and the failure of the sign-in stands (-SignInAnswerMinutes 0 waits with no limit)` | Nobody pressed a key at the question above within its time (10 minutes by default; since 0.10.5). The sign-in is not opened again and the row fails, as after a `no`: in an export the row is `FAILED`; on a new appliance the line `[FAILED] verification of <vm>: ...` follows, and in place with the replacement powered on the row reads `[action needed]`. Nothing was changed while the question waited. `-Resume` continues the row at the step of the sign-in; be at the console then. For a run somebody is sure to come back to, `-SignInAnswerMinutes 0` waits with no limit, and a number up to 1440 waits this many minutes. |
| The sign-in browser shows a page of the identity provider with an error and no login (Omnissa Access: `An error occurred while launching the application. Please contact your administrator.`) | The identity provider does not know the appliance under the address the sign-in was opened at. An appliance presents itself by the host it was called at (`https://<host>:9443/admin`), and the identity provider compares this with the service provider it was given. Two causes. (1) A version before 0.10.6 in `-Mode Deploy`: the sign-in opened at the management address of the INI while the identity provider knows the name. Nothing is wrong with the appliance; answer `no` at the question, let the run end, then run `-Resume` on 0.10.6, or verify the rows with `-Mode Verify`, which signs in at the `Fqdn`. (2) The appliance was never added to the identity provider under this name: add it there, then `-Resume`. |
| `<fqdn> is the new appliance: it reports ip1=<address>, the management address of the INI` | Not an error. A `-Mode Deploy` row signed in at its name (0.10.6), and the appliance behind the name is the one the INI deployed. The seven checks follow. |
| `[FAILED] verification of <vm>: <fqdn> leads to another appliance: it reports ip1=<x>, and the INI deployed ip1=<y>. Nothing was checked on it. ...` | The name in the `Fqdn` column does not lead to the appliance this row deployed: a name record pointing elsewhere, or the wrong name in the workbook. No check ran and nothing was changed on either appliance. Correct the name record or the `Fqdn`, then `-Resume`: the new appliance is not deployed again, only verified. |
| `[warn] the appliance at <fqdn> reports no ip1 in its settings, so it cannot be tied to the management address of the INI (<address>) ...` | The appliance signed in to at its name reports no management address to compare, so the script cannot prove the name leads to the new appliance. The checks run all the same. Check by hand: the name in the `Fqdn` column must resolve to the address in the line. |
| A sign-in page left open shows an error of the identity provider or of the appliance when the administrator comes back (a request or a session which has run out) | The login page has a time limit of its own, set by the identity provider and by the appliance. No switch of this script changes it, `-SignInAnswerMinutes` included. Nothing is lost: at the question type `yes`, and a fresh sign-in opens. |
| `Browser of this run: one window for every sign-in, on a temporary profile of its own (never a profile of this computer). Leave the window open; the script closes it and deletes the profile at the end.` | Not an error. Printed once, at the first sign-in of a run with `-SharedBrowserProfile` (with `-BrowserProfileDir` the line names the folder). One browser window takes every sign-in of such a run (section 7.5). Leave the window open; the page in it says the same. A run with neither switch prints no such line. |
| `Browser of this run closed; its temporary profile is deleted.` | Not an error: the end of the sign-in browser of a run with `-SharedBrowserProfile`, printed last in a run which signed in through it, after a failure and after Ctrl+C too. A run with the default prints no such line: each of its browsers closed with its sign-in. |
| `Browser of this run closed; its profile folder is kept: <folder>. The cookies of the appliances signed in to were deleted from it (<n>); what the identity provider keeps stays.` | Not an error: the end of a run with `-BrowserProfileDir`. Since 0.10.5 the script deletes the cookies of the appliances it signed in to (their admin sessions) from the browser before it closes it; `<n>` is their count. What the identity provider remembers stays in the folder for the next run, so the folder is still kept private (section 15.9). When the line ends at the folder name, no cookie was deleted: the run signed in to no appliance through this browser, or the browser did not answer in time. |
| The console rings before a sign-in although nothing has to be typed | Intended. The bell rings before every sign-in, the ones which pass by themselves included: the script cannot know ahead whether the identity provider will ask. `-NoBell` turns it off. |
| No bell is heard | The bell is a signal to the terminal program, which decides what to do with it: a sound, a flash of the window, or nothing. Check the bell setting of the terminal (and the sound of the machine). Nothing rings with `-NoBell`, which also comes back from the manifest on a `-Resume`. |
| Every sign-in opens a new browser and asks for the password and the second factor | The default since 0.10.5 (0.10.4 shared one browser by default). Every sign-in gets a new, empty browser, which the identity provider has never seen. Add `-SharedBrowserProfile` for one browser per run where the machine allows it (sections 7.5 and 15.9). |
| With `-SharedBrowserProfile` or `-BrowserProfileDir`, the second sign-in still asks for the password, or for the second factor | Not a fault of the run. Whether a later sign-in passes without a prompt is the identity provider's decision: its session ended meanwhile, or its policy asks at every sign-in to the admin application. Sign in. Also expected after the browser window was closed by hand, with Firefox or Safari, and after `[warn] no browser profile for the whole run ...`. |
| The browser window was closed by hand | With one browser for the run (`-SharedBrowserProfile`, `-BrowserProfileDir`), between two sign-ins: nothing fails. The next sign-in starts the browser again and asks for the password again, since the session at the identity provider went with the closed browser. A window or a tab closed in the middle of its sign-in, in either way of signing in, is waited for; after 5 minutes the question above follows: answer `yes`. |
| A tab opened by hand in the window of the run disappears | Since 0.10.5 in one case only: the tab was opened while a sign-in was in progress, so it counted as part of this sign-in and was closed with it. A tab open before a sign-in starts is left alone. Open tabs between two sign-ins, or browse in the administrator's own browser, which the script never touches. At the end of the run the whole window of the run closes, with every tab in it. |
| `ERROR: -Browser '<value>' is not a browser this script knows. Names: Chrome, Edge, Firefox, Chromium, Safari, Brave, Vivaldi, Opera, Arc; or the path of the browser's program.` | The name is not one of the nine. Nothing ran. Correct the name (any letter case), or give the path of the browser's program; a value counts as a path when it holds a `/` or a `\`, or ends in `.exe` or `.app`. |
| `<name>: the browser login failed (-Browser: no browser program at '<path>'. ...)`, `(... <Browser> was not found on this computer. Install it, give its program as a path (-Browser <path>), or omit -Browser to take the first browser found.)` or `(No supported browser found for the SAML sign-in. ...)` | The browser named, or any browser, was not found when the first sign-in needed it; every row needing a sign-in fails the same way. Install the browser, correct the path (the program itself: `chrome.exe`, `msedge.exe`, on macOS the `.app`), or leave `-Browser` out. Then `-Resume`, giving `-Browser` again when its value is to change. |
| `ERROR: -BrowserProfileDir '<folder>' is the profile folder of <browser> on this computer. The script never drives the profile a person browses with: ... Name a folder of its own, for example <folder>; the first sign-in fills it.` | The folder is where an installed browser keeps its own profiles, or lies inside it. Nothing ran. Name another folder, kept for this script (the error gives an example); it need not exist yet. There is no switch to allow a browser's own profile (section 7.5 says why). |
| `ERROR: -BrowserProfileDir '<folder>' holds files and was not made by this script (no uag-signin.html in it). ...` | The folder exists, has files in it, and no earlier run of this script made it. It may be the profile of a real browser, under whatever name or behind a shortcut or a link, so the script does not touch it. Name a new folder (the script makes it), an empty one, or the folder an earlier run made. Nothing was started. |
| `-BrowserProfileDir holds a double quote or a control character; name a plain folder.` or `-BrowserProfileDir '<path>' is a file; it names a folder kept for the sign-ins of this script.` | The value of `-BrowserProfileDir` cannot be used. Nothing ran. Give a plain folder path. |
| `ERROR: -FreshBrowserProfile excludes -SharedBrowserProfile and -BrowserProfileDir: a new profile for every sign-in (the default), or one browser for the whole run.` | Two kinds of profile were asked for at once. Nothing ran. `-FreshBrowserProfile` names the default, a browser per sign-in; `-SharedBrowserProfile` and `-BrowserProfileDir` ask for one browser for the run. Take one side out of the command line. On a `-Resume` the recorded kind comes back unless one of the three is given. |
| `[note] Firefox is driven through WebDriver, which starts a session of its own for every sign-in: no shared browser profile in this run. Chrome, Edge and the Chromium family share one.` (or `Safari`) | Not an error. Printed when one browser for the run was asked for (`-SharedBrowserProfile`, `-BrowserProfileDir`) and the browser is Firefox or Safari. They cannot be the one window of a run: each sign-in opens a browser of its own, asks for the password, and is finished with Enter in the console. Use Chrome or Edge for one sign-in per run. |
| `[warn] no browser profile for the whole run (<reason>); every sign-in opens a browser of its own, as without -SharedBrowserProfile` | With `-SharedBrowserProfile`: the script could not make a profile folder only the current user can read (the reason names why), and it never uses one others can read. The run goes on as with the default; every sign-in asks for the password. Check the temporary folder of the system and its access rights. |
| `[warn] the browser profile folder is not restricted to the current user: <reason>` | With `-BrowserProfileDir`: the script made the folder but could not limit it to the current user. The run goes on. The folder will hold sign-in cookies: move it to a place only the administrator can read (the home folder, a local disk), or set its access rights by hand. |
| `[warn] the temporary browser profile of this run could not be deleted: <folder>. Delete the folder by hand: it holds the sign-in session of the run.` | The browser was closed, but its folder could not be removed (a file still in use, usually). Delete the folder named. Until then it holds the sign-in cookies of the run. |
| `[warn] the browser of this run could not be closed cleanly (<reason>); its profile folder: <folder>` | The end of the sign-in browser failed for the reason given. Close the browser window if it is still open, then delete the folder named (not a folder given with `-BrowserProfileDir`, which is meant to stay). |
| `[warn] the browser of this run still answers on its local port after it was asked to end; close its window by hand. Its profile folder is left in place: <folder>` | At the end of the run the sign-in browser did not close. The script leaves its folder alone, since a folder is not deleted under a running browser. Close the browser window. A temporary folder (`uag-saml-run-...`) can then be deleted by hand; a later run with `-SharedBrowserProfile` also removes it once it is 12 hours old. |
| After a run, a browser window with the page "Leave it open" is still there, and a folder `uag-saml-run-...` lies in the temporary folder | A run with `-SharedBrowserProfile` was ended from outside (its console window closed, the process stopped), so the script could not clean up. Close the window and delete the folder. A later run with the switch deletes forgotten folders of this kind once they are 12 hours old, unless their browser is still open (section 15.9). A run with the default, ended from outside in the middle of a sign-in, leaves the browser of this sign-in and a folder `uag-cdp-...` the same way: close the window and delete the folder. |
| `... the browser login failed (Browser CDP did not start within 60 s. Is port <n> already in use?)` | The browser the script started did not answer on its local port within 60 seconds. Likely causes: with `-BrowserProfileDir`, a browser opened by hand is still open on this very folder, and it took the start for itself: close it (a browser an earlier run of the script left open on the folder is picked up and used, so it is not the cause). On Linux, no desktop session for the window. A browser managed by the organization with remote debugging turned off (the script ends such a browser after the 60 seconds; use another browser with `-Browser`). With the default (a browser per sign-in, always on port 19843), another run of the script signing in at the same moment on the same machine. Then `-Resume`. |
| `[resume] no browser login for <names>: done earlier in this run` or `[resume] no browser login for <names>: past its export in place (the old appliance is off, and its replacement has a sign-in of its own at its verification)` | Not an error. On a resume no browser window opens for the old appliance of these rows: nothing is left to do on it. The replacement is signed in to when its verification starts. |

### 13.3 The dry run of Deploy and Cycle: warnings, the run goes on

| What the console says | Meaning and action |
|---|---|
| `VM folder  : not read` in the placement shown, with `[note] VM folder: <reason>`, or `note: folder: the VM folder was not read (<reason>); the new <vm> is created at the top level of its datacenter unless a folder is named ...` in the plan | 0.11.3: the VM folder of the appliance being replaced could not be found. Nothing stops; the new VM goes to the top level of its datacenter. The reason names the cause: the vCenter account may not read the folders, the VM was not found in the first 300 folders, or vCenter answered in a shape the script does not know. To place the VM: `folder=<path>` in the INI, a workbook column headed `[General] folder`, or the numbered lists (answer `n` at the placement question). |
| `note: folder: no VM folder; the new <vm> is created at the top level of its datacenter, as the placement it copies` | Information: the appliance being replaced sits directly under its datacenter, in no folder, and so will the new one. |
| `[note] datacenter '<dc>' holds more VM folders than the 300 listed here; ...` | The numbered list shows the first 300 folders. A folder not listed is named in the INI (`folder=<path>`) or in a workbook column headed `[General] folder`. |
| `[note] deploys from the baseline of <Name> (saved <date>): <file>` | Information: `IniFile` is blank, so the row deploys from the export saved as its baseline (section 4.5). For a row with `CloneFrom`, `<Name>` is the sibling. |
| `[note] no baseline of <Name> yet: the newest export of a run folder is used (...)` | The row has no baseline, and an export of it was found in a run folder on this machine. Fine for a first try; `-Mode Export -SaveBaseline` makes an export the baseline, the same for every machine. Since 0.11.6 the export used is the newest one fit to deploy from (next line). |
| `[note] run folder <run> is passed over: <why>`, for example `its exports were made with -Redact (each secret value reads [REDACTED]), so its INIs are not fit to deploy from`, `its exports were made with -AdminUIINI (...)`, `the export of <Name> in it did not complete` or `it holds no manifest.json, so how its exports were made is not known` | 0.11.6: a run folder holding an export of the row was read and not used, and the next older one is tried. A redacted export holds no secret values, an Admin UI export has empty OVF keys and quoted values, a failed or interrupted export may be cut short, and a folder without its records (copied by hand) cannot say how it was made. Nothing to do when an older export is used (the line above follows); otherwise see the refusal in section 13.4. |
| `[note] the source of <Name> is no longer found (<why>); this resume deploys the INI its run prepared: <path>`, with `<why>` one of `IniFile not found: <path>`, `no baseline and no export of <Name> in a run folder`, `no baseline, and no export of <Name> from before the run being resumed` or `no baseline, and no export of <Name> fit to deploy from` | 0.11.6, on a resume: the kept INI of the row, or the export its dry run read, is gone, and the run folder holds the prepared INI of the row, exactly one. The resume deploys it, as the run prepared it. Nothing to do when the row is to go on as planned. With no prepared INI (nothing was filled for the row), or several, the error of the source stops the resume instead (section 13.4). A row deployed from an export whose run folder is deleted too stops at the side files of the export, which its prepared INI still points at. |
| `VM folder: '<path>' ([General] folder) exists in datacenter '<dc>' of vCenter <host> (row <Name>)` (or `rows <names>`) under the `vCenter` table | Not an error (0.11.6). The folder the INI or a workbook column names is in vCenter, where the `target` says the VM goes. |
| `[<ini>] [General] folder '<path>' could not be checked in vCenter <host>: <why>. The row goes on; OVF Tool stops at the deployment when vCenter holds no such folder` | 0.11.6: the dry run could not tell whether the folder exists. The reason names why: the datacenter of the `target` not found under its name (or in another letter case), two datacenters of one name, a call refused or failing, an answer showing a filter not applied, two folders of one name side by side, a folder whose own name holds a `/`, or a `target` not in the form `vi://<user>@<vCenter>/<datacenter>/host/<cluster>`. Check the folder by hand in the vSphere Client before the apply. In place the line adds when OVF Tool would stop: after the old appliance is shut down. |
| `[<ini>] [General] folder '<path>': the VM folder <folder> exists in datacenter '<dc>' of vCenter <host>, but the path holds an empty part (a '/' at its start or its end, or two in a row), and how OVF Tool reads it is not known. Write it as <folder>` (or `... the path names no folder, only the top level of datacenter '<dc>' ... Leave [General] folder out ...`) | The folder exists, written with an extra `/`. Write the path as the line says; a path of slashes alone means the top level of the datacenter, where a VM goes when no folder is named. |
| `[note] -NoVCenterCheck: same-named VMs are not looked up, no VM folder is checked and check 1 is not run; uagdeploy replaces a same-named VM without a question.` (in a `Cycle` with `The one guard of the appliances in service left is the workbook: a replacement under a name the workbook gives a VM is refused, for every row with a Name, enabled or not. A row gives a VM its VmName, else its Name, and the name of its deployment (a filled NewName, else name= of its INI), so these names must be the names vCenter holds.`) | No vCenter call is made. In a cycle the refusal of a new VM named like a VM the workbook names still holds, for every row the workbook import reads, enabled or not (since 0.11.6), so the names in `VmName`, `Name`, `NewName` and the `name=` of each INI must be the ones vCenter shows. A row of the sheet with neither an `Fqdn` nor an `IniFile` is not read at all. |
| `admin SAML on, and this session has no console: the appliance is deployed, then its verification needs a browser sign-in at a console, so the row stops there. A -Resume of the run on a console signs in and finishes it; nothing is deployed again` (with `-NoGuide`: `admin SAML on, with -NoGuide: the appliance is deployed, then its verification opens a browser sign-in here, and a sign-in nobody finishes stops the row there (with -NoGuide it is not offered again). ...`) | 0.11.6, a `Deploy` nobody can answer for: the row's INI turns admin SAML on, so its verification needs a person at the browser. The deployment goes on. With no console the sign-in cannot open, and the row stops at its verification. With `-NoGuide` the sign-in opens, and the row stops only when nobody finishes it, since the question to open it again is not asked. `-Resume <run folder> -Apply` on a console finishes the row (Step 3). On a resume of a row deployed or verified earlier, the line names the step left: `the verification of the appliance deployed earlier in this run`, or `the way into service of the appliance verified earlier in this run`. |
| `the replacement boots in service (no quiesceMode=true in its INI, the override columns included), ...` in a `Cycle` | 0.11.6: the new appliance starts in service. Side by side, a pool which holds its address already sends it traffic from its first boot, before its seven checks (and before the import with `-ImportAfterDeploy`); in place it takes the traffic of the old addresses the same way. Add a workbook column headed `[General] quiesceMode` with `true` in the cell of the row, or set `quiesceMode=true` in the INI: the cycle then puts it into service after its checks (with `-ManualCutover` it stays quiesced until the operator un-quiesces it). |
| `the replacement's INI turns admin SAML on, so the run signs in to it through a browser at its verification, after its deployment ..., until a -Resume of the run at a console signs in. ...` in a `Cycle` | 0.11.6: the old appliance of the row signs in with the local admin (`AuthMode` JWT or Basic) and its replacement turns admin SAML on. Nothing is refused: a warning, and the administrator chooses how to run. The line has four parts. First, the step of the sign-in, from where the row stands: `its verification, after its deployment` in a fresh run; on a resume `its verification, deployed earlier in this run`, `its import`, `its second verification`, `its cut-over` or `its way into service`. Second, how a stop comes about: on a console `, and somebody has to sit at the console then; a sign-in nobody finishes, the question to open it again left unanswered, stops the row there`; with no console `; with no console the sign-in cannot open, so the row stops there`; with `-NoGuide` `; with -NoGuide a sign-in nobody finishes stops the row there (it is not offered again)`. Third, what serves meanwhile: `the old appliance still serving` side by side (since 0.11.6, for a row whose cut-over quiesced the old appliance and then failed, `the old appliance quiesced already (earlier in this run; its 503 was not confirmed)`); in place `its old VM shut down by then and its addresses out of service`, or `... its addresses served by the replacement, unverified (it boots in service)` (without `, unverified` for a row stopped at its import or later). Last, what a stopped row does to the run: `a row stopped so stops the run at the end of its block unless -ContinueOnError`, or, in place at the first verification, `the row then reads action needed, which stops the run at the end of its block even with -ContinueOnError`. With nobody to ask (no console, or `-NoGuide`), the words `The run is not refused:` stand before this last part; on a console the part starts with a capital letter. With no console a row of a later block ends `. A row of a later block: the run does not reach it while a row before it stops the run`. Be at the console at the step named, or finish the row later with `-Resume` at a console (Step 5). A row with only a cut-over by hand left (`-ManualCutover`) gets no such line. Since 0.11.6 a resumed row with `AuthMode SAML` past its export gets the line too: no sign-in on its old appliance is left to stop the run before it. |
| `-StayQuiesced keeps quiesced only the rows which boot quiesced. In service from the first boot (no quiesceMode=true in the INI, the override columns included): <rows>.` or `-StayQuiesced: no row boots quiesced (...), so the switch changes nothing: each appliance is in service from its first boot.` in the plan of a `Deploy` | 0.11.6: an appliance whose INI sets no `quiesceMode=true` takes traffic from its first boot; the switch keeps quiesced only what boots quiesced. Set `quiesceMode=true` (in the INI or a column `[General] quiesceMode`) for each row to keep out of service. |
| `[note] CloneFrom '<x>' is not used: IniFile names the INI of the row` | Both cells are filled; the kept INI wins. Clear one of the two. |
| `[<section>] and [<section>] name no certificate: an export never holds a private key ...` | The row deploys from an export, and nothing names the interface certificates. The new appliance will present self-signed certificates. Name the files with the columns `[SSLCert] pfxCerts` and `[SSLCertAdmin] pfxCerts`, or set the certificates in the Admin UI after the deployment. |
| `this INI comes from the export of <Name>: ... It does not carry authentication methods ...` | Information on what the INI of an export leaves out. In a cycle, `-ImportAfterDeploy` brings these settings with its import. Without it, set them in the Admin UI or import the export afterwards (Step 4). |
| `[note] override columns: [General] ip0, ... (a filled cell sets this key for its row; the INI itself is not written)` | Information: the workbook has columns headed `[Section] key`, and their filled cells are applied (section 4.4). |
| `[note] override columns not read by -Mode Export: ...` (or `Import`) | Information: this mode reads no INI, so the columns do nothing in this run. |
| `[note] the column [General] source of the workbook is not used for this row: -OvaPath names the OVA of the run` | `-OvaPath` on the command line wins over the cell. Leave `-OvaPath` out to use the cell. |
| `[note] uagdeploy.ps1 looks for OVF Tool at '<path>' and exits without it` | The path is read from the `uagdeploy.ps1` in use and the file is not there. Install OVF Tool there, add a link at this path (not on macOS, which protects `/usr/bin`), or edit the path in `uagdeploy.ps1` (section 3.5). |
| `line <n>: quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; un-quiesce it after verification` (in a `Cycle` a note: `[note] line <n>: quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; the cut-over un-quiesces it after its checks`, in place ending `the cycle puts it into service after its checks`) | By design: the appliance boots quiesced, out of the load balancer's pool. A `Cycle` un-quiesces it at its cut-over or its step into service, so since 0.11.6 the line is a note there and says what the cycle does; as a note it no longer goes into `errors.log`. A side-by-side cycle with `-ManualCutover` keeps the warning, since the operator un-quiesces the appliance by hand. A `Deploy` un-quiesces it after its verification with `-IntoService` (Step 3, "Into service"); without the switch the last lines of the run name the command which does it later. |
| `quiesceMode '<value>' is not true or false; the 26.09 package honors true alone, so the new appliance boots in service. ...` | A warning, since 0.11.22. Write `quiesceMode=true` to keep the appliance out of service until its checks are over, or `false`. |
| `<n> key(s) with an empty value, dropped by the module (harmless; an Admin UI export writes them): <key> (line <n>), ...` | An Admin UI export writes every key, empty ones included; the module skips an empty key. Nothing to do. |
| `[General] target user '<user>' carries a raw '@'; ovftool expects %40` | OVF Tool's documented locator form percent-encodes the `@` inside the user name (`administrator%40vsphere.local`). The raw form has worked in practice, since OVF Tool splits at the last `@`; switch to `%40` if OVF Tool reports a locator error. |
| `workbook Name '<n>' differs from the INI VM name '<vm>'; the VM takes the name of the INI. To name it in the workbook, fill the NewName column` | Informational: the row label and the VM name differ, which is normal. Fill the row's `NewName` with the VM name wanted (the INI's own name is fine) and the warning goes quiet (section 4.1). |
| `line <n>: [<section>] <key> holds asterisks, the mask an export writes in place of a stored secret: the module sends them to the appliance as the value ...` | The INI came from an export, and this is one of the two keys the deployment package reads from an INI (`accessKey` of `[SecurIDAuth]`, `clientSecret` of `[OpswatEndpointComplianceCheckSettings]`). The new appliance would get the asterisks as its secret. Enter the real value in the Admin UI after the deployment, or write it into the line before it (section 11.1). |
| `line <n>: [SnmpSettings] communityName holds asterisks, the mask of an export and no community name ...` | The 26.09 package does not read this line: it asks for the community name in the child. Nothing to do with a 26.09 package; with another release of the package, empty the line. |
| `[<section>] <key> holds a credential-like value (hidden) in the INI; the prepared INI leaves the line empty, since the module does not read it. ...` | A real password sits in the INI in a line the deployment package never reads. The deployment is unchanged and the copy in the run folder does not hold it. Remove the value from the INI, and change the password if the file was shared (section 11.1). |
| `[adminSAMLSettings] enable=true: the local admin is off from the first boot, so the verification waits for the admin service without a login and opens one browser login on the new appliance ...` | What happens after the deploy of this INI: no local admin, a browser window for the new appliance, the session reused by every later step of the row. The identity provider must know the new appliance's admin host as a service provider; run the deploy interactively. Since 0.10.6 the sign-in of `-Mode Deploy` opens at the `Fqdn` of the row when it is a name (Step 3). |
| `[adminSAMLSettings] signAuthNRequestWithAdminCert is missing, so the module writes false ...` (or `is neither true nor false`) | Since 0.11.14. The module writes `true` for this key only when the INI says `true`; a missing key, an empty value or any other value deploys `false`, and the appliance signs its admin SAML AuthN requests with the Internet interface certificate (its `admin.log` reads `Configuring Internet interface certificate for AuthNRequest signing`). Add `signAuthNRequestWithAdminCert=true` to `[adminSAMLSettings]`, with no space before `=`, to sign with the Admin interface certificate (the Admin UI box "Sign SAML Request with Admin UI TLS certificate"); write `=false` to keep the Internet interface certificate and silence the warning. A deployment package before 26.09 wrote the key under a wrong name and the appliance dropped it. |
| `[Horizon] blastExternalUrl has a path or a query after the host and port ...` (or another Blast or Tunnel key, or several with `have`) | Since 0.11.15. The deployment package of 26.09 checks `blastExternalUrl`, `blastInternalUrl`, `tunnelExternalUrl`, `blastUrls` and `tunnelUrls` (or the older `additional...ExternalUrls` keys) as a host and a port only: a path or a query, such as the UDP port form `https://<host>:443/?UDPPort=<port>`, or even a trailing `/`, is read as part of the port and refused, and the deployment stops at a question for a corrected value (with no console, until its time limit). The appliance accepts such a URL; only the deployment package refuses it. Deploy without the path and the query and add them afterwards in the Admin UI (or let the import of a cycle with `-ImportAfterDeploy` bring them from the old appliance), or deploy with a package whose check is fixed. |
| `line <n>: [<section>] <key> holds a credential-like value (hidden); prefer the module's prompts or the -aw*Pwd parameters, and rotate it if this file was shared` (for `accessKey` and `communityName`: `...; a secret at rest in a plain file; rotate it if this file was shared`) | A password sits in the INI in clear (`apiServerPassword`, a RADIUS secret, the RSA SecurID `accessKey`, an SNMP `communityName`, ...). Remove it and let the module prompt, or pass `-UemPassword` for the UEM console password; rotate it if the file was ever shared. The module has no prompt for `accessKey`: an INI keeping it is deployed as it is (the script then fills nothing into it), or the key is set in the Admin UI afterwards. |
| `line <n>: [General] source is a URL with a user name or a password before its host (hidden), a secret at rest in a plain file. ...` | The INI's own `source` carries a credential. The row is deployed as written; the script shows the URL as `https://***@host/...` in every line and file of its own, and Omnissa's script hands the whole URL to OVF Tool. Prefer a URL without a credential, or a local file (`-OvaPath`). |
| `line <n> holds the replacement character U+FFFD: the file is not UTF-8 text there (saved in another encoding, such as Windows-1252). ...` | The INI was saved in an older encoding and a letter (an umlaut, an accent) on this line cannot be read as UTF-8. Omnissa's module reads the file the same way, so the value would reach the appliance with a wrong character. Save the INI as UTF-8 (section 11.1). |
| `[note] -NoAddressProbe: INI addresses are not probed.` (in an in-place cycle `... are not probed, in place not after the old VM is off either: each new appliance is deployed onto its addresses whatever answers there.`) | The address probe was turned off for this run; a same-address conflict is not caught. In place the switch also skips the probe after the old VM is off, which finds another host still answering on an address of the row and then powers the old VM on again: the new appliance is deployed onto its addresses whatever answers there (the help and the note say so since 0.11.6). |
| `vCenter login: <host:port> (user '<user>')` or `vCenter logins: <host:port> (user '<a>'), <host:port> (user '<b>')` | Not an error: the vCenter Servers of the run and the user name going to each, printed before the first login (section 7.2). Check each host is one of the organization's vCenter Servers. |
| `the INI's target names the user '<x>' for vCenter <host>, and the credential of this run for it is of '<y>': the launch copy keeps the user of the target and takes only the password, ...` under the name of its row | The user inside `target=` and the user of the credential differ. OVF Tool would log in as the first with the password of the second, a failed login at vCenter. Make the two agree. Two spellings of one account bring the warning too; nothing has to change then (section 7.4). |
| `[IDPExternalMetadataN] metadataXmlFile: -RepairIdpMetadata, in place of the INI's pointer to <file>: IdP '<entity>': N certificate value(s) re-wrapped as CA:FALSE over the same public key ...` in the plan, and `re-wrapped: ...; the copy: <path>` at the apply | Not an error. With consent, the prepared INI points at a re-wrapped copy of the IdP metadata in the run folder (section 10.1). The INI and the metadata file stay as they are. |
| `[IDPExternalMetadataN] metadataXmlFile (<file>): the metadata carries an XML Signature. The re-wrap edits a certificate value, which invalidates the signature ...` | The metadata document is signed as a whole, and a re-wrapped copy no longer matches its signature. What the appliance does with such a document is not tested: try one appliance first, or ask the identity provider's administrators for unsigned metadata with a leaf signing certificate. |
| `[IDPExternalMetadataN] metadataXmlFile (<file>): the metadata of the admin IdP '<entity>' could not be inspected for a CA:TRUE signing certificate (...) ...` | The file is not readable XML, or its certificate does not decode. The script cannot tell whether the appliance will accept it. Open the file and check it by hand, or download the metadata again. |
| `[note] -RepairIdpMetadata: an IdP signing certificate marked CA:TRUE is re-wrapped as CA:FALSE over the same public key, in a copy kept in the run folder (UAG-14582); ...` | Not an error: the switch is on, and this is what it does (section 10.1). |
| `[note] -ImportAfterDeploy with -AllowAdminSamlChange and no -RepairIdpMetadata: a row whose export has admin SAML on with an IdP signing certificate marked CA:TRUE ... is refused right after its export ...` | A cycle asks nothing in the middle of its work. Should an export turn out to carry such a certificate, its row stops before any downtime. Add `-RepairIdpMetadata` now to avoid the stop (section 10.1). |
| `line <n> has no '=' and is ignored by the module (the line is not repeated here)` | A line of the INI without `key=value` (a stray word, a broken line). The module skips it; remove it or fix it. The INI check never prints a value. |
| `[warn] [<ini>] the child would ask for <prompts>, and this session has no console to answer at ...; an apply without a console is refused.` | A dry run with no console (a scheduler). The apply would refuse the row (section 3.6): run the apply on a console, or on Windows give `-ThrottleLimit` above 1 with `-AllowChildPrompts`. |
| `[warn] -VerifyVCenterCertificate with no console: OVF Tool's fingerprint question cannot be answered; ...` | With a trusted vCenter certificate nothing is asked. With an untrusted one the child stops before the VM is created (in place the old VM is powered on again). Install vCenter's root certificate on the machine first (section 7.1). |
| `[note] vCenter certificate not verified (the default): the script's vCenter calls and OVF Tool accept any certificate. -VerifyVCenterCertificate verifies both.` | The default since 0.10.0, said once per run (section 7.1). On a trusted management network nothing is to do; elsewhere, or under a policy asking for verified certificates, pass `-VerifyVCenterCertificate`. |
| `[note] the uagdeploy.ps1 in use declares no -noSSLVerify parameter (the 26.09 script does), so the switch is not passed: OVF Tool checks the vCenter certificate itself and may ask to accept its fingerprint in the child.` | A deployment package older than 26.09. OVF Tool may stop at a fingerprint question inside the child: run the children in this console (`-ThrottleLimit 1` for `Deploy`, no `-ThrottleLimit` for `Cycle`) and answer it there, or use the package of the OVA's release. |
| `OVF Tool may ask to accept the vCenter certificate fingerprint` among the prompts of the child | `-VerifyVCenterCertificate` was given: OVF Tool checks the vCenter certificate itself, and whether it asks about the fingerprint for a trusted certificate is not proven yet (0.10.1). The children stay in this console unless `-AllowChildPrompts`, so the question can be answered. |
| `<ini>: [General] target, ds, ... missing; reading the placement of VM '<name>' from vCenter <host>` | Progress, not a warning: the INI lacks vSphere keys and the script reads where the VM being replaced lives (section 11.1). |
| `Prepared INI for <Name>: <n> keys set` (with `, <m> sections left out` or `, <k> keys left empty` when there are any), `(<file> is the source; it is not written)`, then the keys in groups by where each value came from | The plan of the fills: each key the script set, its value, and under which source. Read it before `-Apply`; the administrator's INI stays untouched. |
| `target: the datacenter '<dc>' is taken at the top level of vCenter; -DatacenterFolder names a vCenter folder above it` | With no console the folder question cannot be asked. When the vSphere Client shows the datacenter inside a folder, pass `-DatacenterFolder "<folder path>"`; otherwise nothing is to do. |
| `the placement is not discovered: no vCenter credential (pass -VCenterCredential); [General] ... unset` | With no console the credential cannot be asked for. Pass `-VCenterCredential`. The errors for the missing `target` or `ds` follow under `Validation failed:`. |
| `the INI names no vCenter in target and -VCenter was not given; the placement is not discovered (...)` | An INI without a `target` does not say which vCenter to read. Pass `-VCenter <host>`. |
| `[General] <keys> not discovered for the new <vm>: no VM named '<name>' in vCenter <host> (or the vCenter account cannot see it)` | Side by side a warning; in place the same finding is an error (section 13.4). There is no VM to copy the placement from: the row's `VmName` (else `Name`) is not a VM name in this vCenter, the account lacks read access to it, or this is a first deployment. Put the VM's exact name in `VmName`, or run on a console (the lists follow), or write the keys into the INI. |
| `<n> VMs are named '<name>' in vCenter <host>: <id> (<state>), ...; the script does not choose between them, so no placement is read. The one powered off may be the rollback of an earlier cycle of this row: ...` | Several VMs share the name, so the script copies from none of them. One powered off is usually the rollback of an earlier cycle (section 6.7): delete or rename it in vCenter once it is no longer needed. Otherwise write the keys into the INI. |
| `[<ini>] '<vm>' is free in the folder '<path>' of datacenter '<dc>', the folder the new VM goes to. vCenter holds the name elsewhere, and none of these VMs is replaced: <id> (<state>) in another folder of datacenter '<dc>'` (or `in another datacenter`), with `yes (N elsewhere)` under `Name free` | 0.11.7: a VM of the name sits in another VM folder. It is left alone and read again by its id after the child (section 6, "One rule on names"; not yet proven in the lab). Nothing to do; a VM which must not be lost is better under a name no other VM of vCenter carries until the reading is proven. |
| `Name free of row <name>: checked in the whole vCenter, since <reason>`, or `Name free: vCenter <host> answers under /rest (vSphere 6.5 to 6.7), where the folder filter of the VM list is not proven yet, so the name of each new VM is checked in the whole vCenter` | 0.11.7: the folder of the new VM could not be read without a doubt (the reason says why), so the row is judged as up to 0.11.6: a VM of the name anywhere in vCenter counts. |
| `Name free: the step untouched of row <name> reads failed in this run folder (a VM kept outside the folder of a new VM was gone, changed or not readable after a child), so the folder of a new VM decides nothing for the rest of this run; the name of each new VM is checked in the whole vCenter, as through 0.11.6` (or `reads skipped`) | 0.11.7, on a resume: an earlier process of this run met a VM kept in another folder gone or changed after a child, so this run folder no longer leans on the folder. A row whose name a VM in another folder holds is refused now: give it a name of its own, or start a new run. With `reads skipped` (a child left running after its time, or an earlier child of a `Deploy` row still running when the resume began) a cycle reads the VMs when it resumes this row alone (`-Only <name>`, once its child has ended); a `Deploy` starts a new run for the rows left. |
| `[<ini>] -InPlace under the same VM name '<orig>': the old VM (<id>) sits in <where>, outside the folder the replacement goes to (<folder>), so it is neither renamed nor deleted ...` | 0.11.7: the replacement takes the old VM's name in another folder, and the old VM stays the rollback under its own name (section 6.7). Delete or rename it after the soak period: the next cycle of the row stops at two VMs of one name. |
| `NIC <n> of '<name>': the port group '<id>' has no name in the answers of vCenter; <key> not discovered` | The port group of this adapter could not be named (the account cannot see the network, usually). Side by side the key stays unset; in place the row is refused (section 13.4): write it into the INI, or choose it from the list on a console. |
| `[<section>] is left out of the prepared INI: no credentials file for the Workspace ONE Intelligence settings '<name>' (...); configure it in the Admin UI after the deployment` | `-NoIntelligence`, or the answer no at the question (section 11.2). The appliance deploys without this section; upload the credentials file and set the feature up in the Admin UI afterwards. |
| `[General] source is a URL (<url>): OVF Tool reads the OVA from it inside the child; this script does not fetch it, so the file is not checked here` | Informational. The release of the OVA and the file itself are checked by OVF Tool only; a wrong URL shows as a failed child. |
| `the INI changed since this run prepared it; the resume deploys the prepared INI of the run folder (<file>), as the run started. ...` | On `-Resume`: the administrator's INI was edited after the run prepared its copy. The run goes on with the copy it started with. To take the edited INI instead, delete the `.prepared.ini` file named in the line and resume. A row whose source is gone (the note `the source of <Name> is no longer found ...` above) gets no such line: no INI is left to compare. |
| `the workbook row sets <keys>, and the prepared INI of the run folder (<file>) does not carry it: the resume deploys the prepared INI as the run prepared it. To prepare the row again from the workbook, delete this file and resume, or start a new run` (`<keys>` such as `[General] quiesceMode` or `[General] name (the NewName column)`; with several keys `does not carry them`) | 0.11.6, on `-Resume`: a cell of the row was filled or changed after the run prepared its copy, and the resume deploys the copy as it is. The line names the keys, never a value. To have the cell count, delete the `.prepared.ini` file named in the line and resume (the row is prepared again from the workbook), or start a new run. A changed `NewName` of a row whose child ran already then meets the refusal of section 13.1: the resume continues the VM its run deployed. |
| `the replacement boots in service (no quiesceMode=true in the prepared INI of its run folder), ... This resume deploys the prepared INI of the run folder as the run prepared it, so a column or a line added now is not in it: delete this one file of the row (its .prepared.ini under deploy/ in the run folder) and resume to prepare the row again from the workbook, or start a new run` in a `Cycle` | 0.11.6, the warning of a replacement which boots in service (above), on a resume whose row deploys its prepared INI. A column `[General] quiesceMode` added now is not in this copy, so the advice of the warning says how to make it count: delete the one file and resume, or start a new run. |
| `[<ini> (row <Name>)] ...` in a line of the vCenter lookup or of the folder check | 0.11.6: several rows name one INI (a template, or the export of one sibling), so each line of the lookup names its row next to the INI, and each warning stands under its own row. Nothing to do but read the row named. |
| `[note] no console to ask at: a guest shutdown refused, or not done within -ShutdownWaitSeconds, is not followed by a hard power-off; the row then fails at its shutdown. A VM whose guest shutdown was refused keeps serving; one whose guest shutdown was accepted may still power off by itself, and its row then reads action needed. -ForcePowerOff allows the hard power-off` (or the same starting `-NoGuide: no question is asked, ...`) | An in-place cycle which cannot ask (section 9.9). Nothing is wrong yet: a VM which shuts down through its guest passes. Add `-ForcePowerOff` when an unattended run should power a stuck VM off. |

### 13.4 The dry run of Deploy and Cycle: refusals, nothing is created

| What the console says | Meaning and action |
|---|---|
| `row <n> [<Name>]: IniFile is blank and no export of <Name> was found: no baseline (...) and no export in a run folder under ... Save one with -Mode Export -SaveBaseline -Only <Name>, or name a kept INI in IniFile` | The row has no INI and no export to deploy from. Run the command it names (section 4.5), or fill `IniFile`. |
| `row <n> [<Name>]: IniFile is blank and no export of <Name> fit to deploy from was found: no baseline (...), and the <n> run folder(s) under ... holding an export of it were passed over (the notes of the INI checks say why). ...` | 0.11.6: exports of the row exist, but each was passed over (section 13.3, `run folder <run> is passed over`): made with `-Redact` or `-AdminUIINI`, not completed, or with no records. Save a complete export as the baseline with the command the line names. |
| `row <n> [<Name>]: IniFile is blank and no export of <Name> from before the run being resumed was found: no baseline (...), and <n> run folder(s) under ... holding an export of it started at or after the run being resumed and were not read (a resume deploys from what its dry run could read). ...` (with older folders passed over too, `<m> older run folder(s) holding one were passed over (the notes of the INI checks say why).` before the advice) | 0.11.6, on a resume: the only exports of the row left come from runs started at the same time as the run being resumed or later (by the start each `manifest.json` records), a copy of the run folder itself included. A resume deploys only from what its dry run could read, so it reads none of them. Save a baseline with the command the line names, or name a kept INI in `IniFile`. When the run folder holds the prepared INI of the row, the resume deploys it instead, with a note (section 13.3). |
| `row <n> [<Name>]: the replacement would take the VM name '<vm>', the name of the VM it replaces (...). Side by side the old appliance keeps serving until its cut-over, and uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power the serving appliance off and delete it. This is refused with or without -AllowOverwrite and -NoVCenterCheck. ...` | 0.11.6: a side-by-side cycle would delete the appliance it keeps serving. Give the new VM a name of its own (`NewName`, or `name=` of its INI); or rename the old VM in vCenter first and put its new name in `VmName` (section 6.2); or replace the appliance in place with `-InPlace -RenameOld`. No switch lifts the refusal. Names compare without regard to letter case. |
| `row <n> [<Name>]: the replacement would take the VM name '<vm>', the name of the old VM of row <m> [<Other>] (...), which keeps serving until the cut-over of <Other>. uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power this VM off and delete it. This is refused with or without -AllowOverwrite and -NoVCenterCheck. The ways on: a name of its own for the replacement (the NewName column, or name= of its INI); or, when the VM of row <m> carries another name in vCenter, this name in its VmName cell` (in place `which serves until its own shutdown and then stays powered off as the rollback of <Other>` and `-AllowOverwrite and -RenameOld`) | 0.11.6: two rows of the run, and the new VM of one would take the name of the old VM of the other (its `VmName`, else its `Name`; in parentheses `'<vm>' in its VmName column` or `'<vm>' in its Name, VmName being blank`). No switch lifts it. Give the new VM a name of its own, or, when vCenter shows the old VM of the other row under another name, put this name in its `VmName` cell. When the two rows were meant to swap names, deploy under new names and rename by hand after the run. A row whose INI targets another vCenter Server than the new VM takes no part in this rule and the two below, since OVF Tool replaces a VM in the vCenter of its target only; the host is compared as each INI writes it in `target`, so an alias and the full name of one vCenter count as two servers. |
| `row <n> [<Name>]: the replacement would take the VM name '<vm>', which the workbook names as the VM of row <m> [<Other>] (...). This row is enabled and not selected in this run, so its VM counts as an appliance in service, whatever -Only and -Environment select. uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power a VM of this name off and delete it; this is refused with or without -AllowOverwrite and -NoVCenterCheck. The ways on: a name of its own for the replacement (the NewName column, or name= of its INI); or, when the VM of row <m> carries another name in vCenter, this name in its VmName cell; or, when row <m> describes the appliance this cycle creates, its row left not enabled until the cycle is done` | 0.11.6: the other row is enabled and left out of this run by `-Only` or `-Environment`, so the script takes its VM for an appliance in service. Three ways on, as the line says. The third is for a workbook which already holds a row for the new appliance itself (for later `Export` and `Verify` runs): set its `Enabled` cell to `N` until the cycle is done. In place the switches named read `-AllowOverwrite and -RenameOld`. Under `-NoVCenterCheck` the third way reads `or, when row <m> describes the appliance this cycle creates, the run without -NoVCenterCheck, its row left not enabled until the cycle is done: vCenter then decides`. A match on the `NewName` cell of the other row, or on the `name=` of its INI (under `-NoVCenterCheck` only; in parentheses `'<vm>' in its NewName column, the name it gives the VM of its deployment` or `'<vm>' in name= of its INI, ...`), is refused `with or without -AllowOverwrite`, its second way is `when the VM of the deployment of row <m> carries another name, this name in its NewName cell`, and its third `the run without -NoVCenterCheck: vCenter then decides`. |
| `row <n> [<Name>]: the replacement would take the VM name '<vm>', which the workbook names as the VM of row <m> [<Other>] (...). This row is not enabled, but under -NoVCenterCheck the workbook is the one guard of the VMs it names, so every row with a Name in it counts, enabled or not, ... this is refused with or without -AllowOverwrite. The ways on: a name of its own for the replacement (the NewName column, or name= of its INI); or the cells of row <m> corrected (Name, VmName, NewName) when it describes no VM any more; or the run without -NoVCenterCheck, where vCenter decides` | 0.11.6, under `-NoVCenterCheck` only: no vCenter lookup can tell whether the VM the other row names still exists, so its name counts even though the row is not enabled. Give the new VM another name; or, when the other row describes no VM any more, correct its cells (for a match on its INI the list adds `, or name= of its INI`); or run without `-NoVCenterCheck`, where vCenter shows which VMs exist. |
| `... (the NewName column, or name= of its INI; not on this resume, since the run launched the replacement of this row as '<vm>' already: another name needs a new run) ...` inside one of the refusals of this table | 0.11.6, on a resume: the child of the row ran already, under the name in the line, and a resume continues this replacement, so it takes no new name (section 13.1). Follow one of the other ways the line names, or start a new run. |
| `[<ini>] a VM named '<vm>' exists in vCenter <host> (power state <state>); ... It is the old VM of row <Other> (<id>, found under '<name>', ...), which a cycle side by side never powers off or deletes; OVF Tool would do both. This is refused with or without -AllowOverwrite. ...` (or `It is the old VM of this row ...`) | 0.11.6: side by side, vCenter shows the VM under the new name is the old VM of a row, found under the name the workbook gives it. Give the new VM a name of its own. |
| `[<ini>] a VM named '<vm>' exists in vCenter <host> (power state POWERED_ON); ... Side by side the cycle keeps every old appliance serving, and the script knows them only by the names the workbook gives them (VmName, else Name), so no switch lets OVF Tool replace a VM which is not powered off: this one may be one of them ...` | 0.11.6: side by side, a running VM holds the new name, and the script cannot tell it from an old appliance. When the line adds `vCenter <host> holds no VM named '<x>', ...`, the row's own old VM was not found under its workbook name: put the name vCenter shows in `VmName` (renaming the old VM first when it carries the new name). When the VM is no appliance of the workbook and may go, power it off first and pass `-AllowOverwrite`; otherwise choose another name. On a resume after a failed deployment of the row, the line ends `power it off first: the resume then replaces it`: a VM the earlier attempt left, once off, is replaced with no switch. Since 0.11.6 a VM counts as left by the earlier attempt only when the run folder shows a launch for the row. |
| `[<ini>] a VM named '<vm>' exists in vCenter <host> (power state <state>); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. In place the cycle shuts down one VM for this row, its old VM, and this is another VM which is not powered off: it may serve, as the appliance of another row or of none. So no switch lets OVF Tool replace a VM which is not powered off and is not the old VM of the row. Power it off first (-AllowOverwrite then replaces it), or give the replacement another name (the NewName column, or name= of its INI)` | 0.11.6, in place: a running VM holds the name of the new VM and is not the old VM of the row (a VM of a row not enabled, of another name in the workbook, or of no row at all). The cycle shuts down only the old VM of the row, so OVF Tool would power this VM off and delete it while it may serve. No switch lifts the refusal, `-AllowOverwrite` included. Give the new VM another name; or, when the VM may go, power it off in vCenter, and `-AllowOverwrite` then replaces it. The VM a restore of the row recorded on a resume (its own earlier attempt) is not refused. With `-RenameOld` the advice reads `Rename or remove it in vCenter, or give the replacement another name (...)` (next row). |
| `[<ini>] a VM named '<vm>' exists in vCenter <host> (power state <state>); ... would replace it. Rename or remove it in vCenter, or give the replacement another name (the NewName column, or name= of its INI).` (or `... It is not the VM the earlier attempt of this run left behind (<id>): rename or remove it in vCenter, or give the replacement another name (...).`) in a run with `-RenameOld` | 0.11.6: the run of the row with `-RenameOld` meets a VM under the name of the new VM. `-RenameOld` and `-AllowOverwrite` exclude each other, so the line names no switch, where a run without `-RenameOld` reads `Use a new name, or pass -AllowOverwrite.`. Rename or remove the VM in vCenter, or give the new VM another name. |
| `[<ini>] a VM named '<vm>' exists in vCenter <host> (power state <state>); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. This run kept it for this row (<ids>): a lookup or guard of this run folder found it outside the folder the new VM goes to and promised to leave it alone, so no switch lets OVF Tool replace it, -AllowOverwrite included. Rename or remove it in vCenter, or give the replacement another name (the NewName column, or name= of its INI).` (also in the `not launched: ...` line of the guard before a launch) | 0.11.7, on a resume: an earlier process of this run found the VM in another folder and kept it for the row, and now the name is judged on the whole vCenter (the per-folder rule closed after a step `untouched` failed or was skipped) or the VM sits in the folder of the new VM. A child may have changed it since, so `-AllowOverwrite` does not let OVF Tool replace it, and the earlier-attempt rule of a cycle does not take it for the VM a failed launch left. Rename or remove the VM in vCenter once it is known to be no longer needed, or give the new VM another name; then `-Resume`, or start a new run. |
| `[<ini>] [General] folder '<path>' is not in vCenter <host>: datacenter '<dc>' holds no VM folder '<name>' inside '<parent>' which the vCenter account of this run can see, so OVF Tool would stop at the deployment. Create the folder in vCenter first, or correct ...` (for a folder at the first level `at its top level` in place of `inside '<parent>'`) | 0.11.6: the folder the INI or a workbook column names is not there, or the vCenter account cannot see it. A name in parentheses says what vCenter holds near it (`vCenter spells it '<name>'`, a `\` for a `/`, a path written from `vm`). Create the folder, or correct the path where the line says: the INI, the cell of the column, both, or, on a resume, the prepared INI of the run folder (delete it, so the resume prepares the row again). In place on a resume whose old VM is off already, the line says so and how the appliance comes back. |
| `row <n> [<Name>]: CloneFrom '<x>' names no row of the workbook (the Name of a row is expected)` | `CloneFrom` takes the `Name` of another row, not a host name and not a file. Correct the cell. |
| `-SaveBaseline keeps the complete, deployable export of each appliance: it cannot be combined with -NoIni, -Redact or -AdminUIINI` | A baseline is what a later run deploys from. Leave the three switches out of the run which saves it. |
| `Validation failed:` followed by `row <n> [<name>]: ...` lines, then `ERROR: <n> validation error(s). Nothing was done.` | One or more INI findings; each line names the row, the line of the INI and the rule. Fix the INIs, run the dry run again. |
| `line <n>: the key '<key>' is skipped by the module's reader: its key=value match (uagdeploy.psm1 ImportIni) allows no space before '=' ... The value is not repeated here.` | The module reads `key=value` only: a space before `=` makes the line vanish and the appliance deploys without the key (proven on the stock reader). Remove the space before `=`; a space after it is fine. |
| `line <n>: the module reads this line as the key '<key>' (the text before '=' is '<text>'; the value is not repeated here)` | The text before `=` is not the key it looks like (a stray character, a tab). Retype the key. |
| `[General] name '<vm>' is longer than 32 characters (uagdeploy.ps1 rejects it)` | `uagdeploy.ps1` refuses a VM name over 32 characters. Shorten the name where it comes from: the `NewName` cell of the row when it is filled, else `name=` of the INI. |
| `[General] ip<N> is set and netmask<N> is missing; the deployment package stops there ...`, `[General] ipMode<N> '<value>' needs the IPv4 address ip<N> ...`, `[General] ipMode<N> '<value>' is no address mode the deployment package knows ...`, `[General] v6ip<N> is set and v6ipprefix<N> is missing; the deployment package stops there ...` or `[General] ipMode<N> '<value>' needs the IPv6 address v6ip<N> ...` | Since 0.11.22. The module knows eleven IP modes (`DHCPV4`, `STATICV4`, `STATICV6`, `STATICV4+STATICV6` and the other pairs of these with `DHCPV6` and `AUTOV6`), and ends the deployment inside the child at an address with no netmask or prefix length. Correct the key, in the INI or in an override column. An export made before 0.11.22 may hold these keys in a form the module does not read: export the appliance again. |
| `row <n> [<Name>]: column '<header>' names a credential-like key; a password or a secret never belongs in the workbook ...` | A column of the sheet is headed with a key holding a secret. Remove the column: the script asks for the password, or reads it from a vault (section 7). If a real password stood in the cell, change the password: the workbook is a file many people open. |
| `row <n> [<Name>]: column '[General] name': the VM is named by the NewName column; remove this column` | Use the `NewName` column for the VM name (section 4.1). |
| `row <n> [<Name>]: the cell of column '<header>' carries a vCenter password ...` (or `... is a URL with a user name or a password before its host ...`) | A secret stands in the sheet. Write the target as `vi://user@host/...` and the OVA location without a user name; the script takes each password once per run. |
| `row <n> [<Name>]: the columns '<a>' and '<b>' name the same key; keep one` | Two columns are headed with one section and key (their spelling differs in blanks or in letter case). Delete one. |
| `row <n> [<Name>]: the cell of column '<header>' holds a line break; type the value as one line` | Often pasted along from another cell. Type the value again. |
| `VM name '<vm>' is used by <ini> (row <a>), <ini> (row <b>)` | Two rows name one INI and neither has a `NewName` of its own, so both would deploy one VM name. Fill `NewName` in each row (section 4.4). |
| `address <a> is used by <ini> (row <a>) ip0, <ini> (row <b>) ip0` | Two rows name one INI and share an address of it. Give each row its own, with the columns `[General] ip0` and `[General] ip1` (section 4.4). |
| `the NewName of the workbook cannot be written into the prepared INI as [General] name: ...` | The `NewName` cell holds a line break (often pasted along from another cell). Type the name again as one line. |
| `workbook NewName '<n>' differs from the INI name '<vm>' and this plan was made without the preparation ...` | Not expected in a run of the script: its dry run always prepares a row. Report it with the console log (section 16). |
| `[General] name '<vm>' holds a quote, a backtick, a '$' or a control character; this script refuses such a VM name for its own safety (uagdeploy.ps1 itself checks only the length, 1 to 32 characters): use letters, digits, '.', '-', '_' and spaces in the VM name` | Since 0.10.1. Such a character could break the child's command or reach a window title; a control character shows as `?`. The rule is this script's own, not the package's. Rename `name=` (and `NewName`). |
| `line N: the section header has surrounding whitespace (the line is not repeated here); ...` or `line N: a section header (the name is not repeated here) appears again (first at line M); ...` | The INI check names the line and never repeats it, since a damaged header line can hold a value. Open the INI at the line named: remove the blanks around `[Section]`, or join the two sections of one name. |
| `[General] <keys> not discovered for the new <vm>: ...; in place the old appliance would be shut down first: write the network keys into the INI, or answer the placement questions` | Since 0.10.1. In place, the discovery could not fill a network key of the INI's `deploymentOption`, and the old appliance would be down before OVF Tool met the gap. Write the key into the INI, or run the dry run on a console and answer the placement questions (section 11.1). |
| `Pre-deployment checks failed:`, then `[<ini>] the child would ask for <prompts>, and this session has no console to answer at ...`, then `<n> pre-deployment error(s): a child prompt with no console to answer it. Nothing was deployed.` | An apply with no console met a row whose child would ask for something (section 3.6). Run the apply on a console, or on Windows give `-ThrottleLimit` above 1 with `-AllowChildPrompts`. Nothing was exported or shut down. |
| `line <n>: [<section>] <key> is wrapped in double quotes ... (UAG-14474 in the release notes of Omnissa, listed as resolved in 26.09.1, not proven with this script yet). Remove the quotes.` | An Admin UI export quotes values holding `;` or `#`; with the 26.09 package the module keeps the quotes and the appliance discards the whole configuration at first boot. Omnissa lists the defect as resolved in 26.09.1; the script has seen no deployment with quotes succeed and refuses them on every release. Remove the quotes. |
| `[<section>] cgConfigurationId is the REST name; the module reads cgConfigId only ...` or `[<section>] memConfigId is not read by the module (memConfigurationId is) ...` | The UEM configuration ID key carries the wrong name for the module; the gateway would deploy without it. Rename the key as the line says, or re-export the INI with this version. |
| `[SAMLServiceProviderMetadata] metadataXml1 points at identity-provider metadata (IDPSSODescriptor, no SPSSODescriptor) ...` or `[IDPExternalMetadata1] metadataXmlFile ... no IDPSSODescriptor` | The file under the section is metadata of the other kind. The appliance refuses it at first boot (`UAGW00384`) and stores nothing while the deploy reports success. The IdP's metadata belongs under `[IDPExternalMetadataN]` only; `[SAMLServiceProviderMetadata]` takes a service provider's metadata, or goes away. |
| `No deployment script: pass -UagDeployScript <path to uagdeploy.ps1>.` | A run with no console or with `-NoGuide` (on a console the script asks for the path). Pass `-UagDeployScript` with the path to Omnissa's `uagdeploy.ps1`; `uagdeploy.psm1` must sit next to it. |
| `yes` under `Name free` in the `vCenter` table | Informational, not a refusal: the VM-name lookup found no VM of the INI's `name=`, the normal result for a new name. `Name free: yes when no VM in vCenter holds the name of the new VM.` |
| `a VM named '<vm>' exists in vCenter` | The replacement name is in use in the VM folder the new VM goes to (since 0.11.7; a VM of the name elsewhere does not count, and one more line names the folder: `'<vm>' is taken in <folder>, the folder the new VM goes to, or in a folder below it: vCenter lists <ids> for this folder ...`). Choose a new name (recommended) or pass `-AllowOverwrite` after reading section 12. In a cycle the switch holds only for a VM which is powered off and is no old VM of a row, in place also for the old VM of the row itself (since 0.11.6; the rows `It is the old VM of row ...`, `no switch lets OVF Tool replace a VM which is not powered off` and `In place the cycle shuts down one VM for this row` near the top of this table). |
| `Pre-deployment checks failed:` followed by one line per finding, then `ERROR: <n> pre-deployment error(s). Nothing was deployed.` | The VM-name lookup or the address probe found a conflict. Fix the INIs or pass the switch each line names, then run again. |
| `[<ini>] -InPlace: no VM named '<old>' in vCenter <host> for the appliance being replaced (<fqdn>); put its vCenter name in the VmName column` | The old VM was looked up by `VmName` (or `Name`) and not found. Put its exact vCenter name in `VmName`. |
| `[<ini>] -InPlace: VM '<old>' of the appliance being replaced is POWERED_OFF; the export needs it running` | Power it on first; when nothing is to be exported, deploy on its addresses with `-Mode Deploy` instead. On a resume of a row whose export is done earlier in the run, an old VM already off (found by its recorded id) passes with a line saying so. |
| `[<ini>] -InPlace under the same VM name '<old>': after the export and the shutdown, ovftool --overwrite DELETES the old VM ...` | The INI's `name=` equals the old VM's name. Four ways on (section 9.2): let the new VM go to another VM folder than the old one (`[General] folder`; section 6.7, not yet proven in the lab); give the replacement another name (the old VM then stays powered off as the rollback); pass `-RenameOld`, which renames the old VM first and keeps it as the rollback (section 9.8); or pass `-AllowOverwrite` and accept the export as the rollback. |
| `-InPlace needs the vCenter API for the shutdown of the old appliance; it cannot be combined with -NoVCenterCheck.` | Drop `-NoVCenterCheck`: the shutdown goes through vCenter. |
| `[<ini>] address <ip> is in use (answers ICMP, TCP 443 open, TCP 9443 open); a new appliance on it conflicts with the running one. Power the old appliance off first, or pass -AllowAddressInUse.` | The INI's `ip0` or `ip1` belongs to a running appliance. A replacement needs its own addresses (a `Cycle` keeps both appliances up); for a rebuild in place, power the old appliance off first; pass `-AllowAddressInUse` only when the answer is expected (a reserved address with a placeholder VM, for example). |
| `[General] target is missing` or `[General] ds is missing`, after a line saying the placement was not discovered | The script could not fill the key; the warning above the error says why (no credential, no vCenter named, no VM to copy from, a failed login). Fix the cause, or write the key into the INI. |
| `the INI holds a credential-like value ([<section>] <key>; hidden) and the preparation changes the INI (...): the prepared INI of the run folder would keep it. ...` or `target= carries a vCenter password and the preparation changes the INI (...) ...` | The INI holds a password, and a fill would copy the INI into the run folder (section 11.1, no secret in the prepared INI). Take the value out of the INI (the module asks for it in the child; `-UemPassword` hands the UEM one over; the vCenter password is asked for once per run), or write the missing vSphere keys into the INI by hand so nothing has to be filled. |
| `the INI is not UTF-8 text (line <n> holds a byte which is no UTF-8 text; saved in another encoding, such as Windows-1252?) and the preparation changes the INI (...) ...` | The script would have to copy the INI to fill a key, and a file in an older encoding cannot be copied byte for byte. Save the INI as UTF-8, or write the keys the line names into the INI by hand (section 11.1). |
| `[Horizon] endpointComplianceCheckProvider=<name> names the compliance check provider of [<section>], a section left out of the prepared INI (...) ...` | Workspace ONE Intelligence is left off (`-NoIntelligence`, or the answer no), and the Horizon section still names the provider the section left out defines. What an appliance does with a provider it does not hold has not been tried in the lab, so the row is refused. Take the key out of the INI as well and set the provider in the Admin UI after the deployment, or name the credentials file with `-IntelligenceCredentials` (section 11.2). |
| `[<section>] encodedCredentialsFile=<value> not found (Workspace ONE Intelligence credentials ...). ... Name the file with -IntelligenceCredentials @{ '<name>' = '<file>' }, or pass -NoIntelligence to leave Workspace ONE Intelligence off` | The INI points at a credentials file which is not there, and the run could not ask (no console, or `-NoGuide`). Pass one of the two parameters (section 11.2). |
| `[<section>] names the Workspace ONE Intelligence settings '<name>', but no [WorkspaceOneIntelligenceSettingsN] section holds this name with an encodedCredentialsFile; the module exits the deployment on it. ...` | The INI uses Intelligence settings it never defines with a file, the usual state of an INI made from an export. The same two parameters settle it (section 11.2). |
| `-IntelligenceCredentials['<name>']: Not found: <path>` | The file named for this settings name does not exist. Every file of the table is checked before any row is read. |
| `-RenameOld belongs to -Mode Cycle with -InPlace ...`, `-RenameOld needs -InPlace ...` or `-RenameOld and -AllowOverwrite exclude each other ...` | `-RenameOld` only makes sense where an old VM is shut down and kept: an in-place cycle. With `-AllowOverwrite` ovftool deletes the old VM, so the two contradict each other. Drop one switch (section 9.8). |
| `-OldVmSuffix '<s>' cannot be used: <reason>.` | The suffix is empty, starts or ends with a space, holds a slash, a backslash, a percent sign or a line break, or is longer than 40 characters. Choose a plain suffix such as `-old` or `_2606`. |
| `[<ini>] -RenameOld: a VM named '<name>-old' exists in vCenter <host> (...). The check of the suffixed name looks at the whole vCenter, as the rename may fail on such a VM (a rename which fails stops the row before any downtime). Pass another -OldVmSuffix; or, when the replacement goes to another VM folder than the old VM '<name>', leave -RenameOld out: ...` | The name the old VM would take is in use, typically by the old VM of an earlier upgrade. Pass another `-OldVmSuffix`, or remove or rename the earlier VM in vCenter after its soak period. When the new VM goes to another VM folder, no rename is needed at all (section 6.7). |
| `[<ini>] -RenameOld: the suffixed name '<to>' has <n> characters; vCenter takes 80 for a VM name. Pass a shorter -OldVmSuffix` | The old name plus the suffix is too long for vCenter. |
| `[<ini>] -InPlace: <n> VMs are named '<old>' in vCenter <host> (<id> <state>, ...); the script does not choose between them. Where they sit: <id> (<state>) in the folder '<path>' of datacenter '<dc>'; ...` | Several VMs carry the name of the VM to shut down, in different folders. After a cycle which kept both VMs under one name (section 6.7) the one powered off is the rollback VM of the earlier cycle: delete or rename it once it is no longer needed, and the next run finds the VM of the appliance under its name. Otherwise the script never guesses which one serves the appliance: give the right VM a name of its own in vCenter and put it in `VmName`. |
| `[<ini>] -InPlace: the VM of the appliance being replaced (<id>, last known as '<name>') no longer exists in vCenter <host>; the row cannot go on in place ...` | On a resume: the VM this run recorded is gone from vCenter (deleted by hand). The rollback is the export under `export/<Name>/`; deploy on the addresses with `-Mode Deploy`. |
| `HTTP 404: <host>:<port> has neither /api/session (vSphere 7 and 8) nor /rest/com/vmware/cis/session (vSphere 6.5 to 6.7); it is not a vCenter Server.` | The host in `target` (or `-VCenter`) answers, but not as a vCenter: an ESXi host, a wrong name, a proxy in between. For an ESXi host pass `-NoVCenterCheck` and write the vSphere keys into the INI (section 7.2). |
| `vCenter API login at <host>:<port> failed: ... (seen by the placement discovery; not tried a second time). ...` | The login was refused once, during the placement discovery, and is not repeated, so one wrong password counts once against the account. Check the credential and run again. |
| `[IDPExternalMetadataN] metadataXmlFile: the signing certificate of the admin IdP '<entity>' is marked CA:TRUE (<file>); UAG 26.06 to 26.09.0 drop it (UAG-14582; ...), so the admin SAML login of the new appliance would fail while its INI turns the local admin off. Give -RepairIdpMetadata ...` | The INI turns admin SAML on, and the appliance would not accept the signing certificate of its identity provider: nobody could sign in to the Admin UI. Nobody was there to ask, or the answer was no. Add `-RepairIdpMetadata` for a re-wrapped copy, or point the INI at metadata with a leaf signing certificate (section 10.1). |
| `[IDPExternalMetadataN] metadataXmlFile (<file>): the signing certificate of the admin IdP '<entity>' is marked CA:TRUE and its re-wrap failed (...). Nothing is deployed for this row: ...` | The re-wrap could not be made or did not pass its own checks (the public key, the XML). The script never uses a half-made copy. Get metadata with a leaf signing certificate from the identity provider's administrators. |
| `-NoPlacementDiscovery: the placement discovery is off, so no vSphere key is filled ([General] <keys> unset); in place the old appliance would be shut down first: write the network keys into the INI, or leave -NoPlacementDiscovery out` | In place, the script will not let OVF Tool choose a network after the old appliance is down. Write the network keys named into the INI, or let the script read them from the old VM (section 11.1). |
| `[<ini>] the INI names the Admin UI user '<user>' ([AdminUserN]), and nobody can be asked for its password here (no console, or -NoGuide)` | Give `-AdminUserSecretName @{ '<user>' = '<secret name>' }`, or run on a console (section 11.3). |
| `[AdminUserN] name '<name>' holds a character other than a letter, a digit, '_' or a backslash` or `... is longer than 35 characters` | The module exits the deployment on such a name. Correct the name in the INI. |
| `The password of the Admin UI user '<user>' cannot be used: contains ';' or ':' ...` | The module splits `-newAdminUserPwd` on these characters, or the password misses the policy of the INI. Store another password in the vault, or type another one. |

### 13.5 After the deploy: the new appliance

| What the console says | Meaning and action |
|---|---|
| `[FAILED] <vm>: exit code 0 but no "UAG virtual appliance <name> deployed successfully" line` | The module exited on its own validation (it exits 0 then). Read `deploy/<Name>/<vm>.transcript.txt`; the module's own message names the key. |
| `[note] <Name>: launch copy <path> of an interrupted run deleted (its child has ended)` or `[warn] <Name>: launch copy <path> kept: its child (pid N) still runs; resume again once it has ended` | On a `Deploy` resume: the launch copy holding the vCenter password, left by an interrupted run, is deleted once its child has ended. A copy kept is deleted by the next resume. |
| `waiting for the admin API ... not yet` for the whole window | The appliance did not come up, or its management address is not the INI's `ip1` (two or three NICs) or `ip0` (one NIC), or 9443 is filtered. Open the VM console; `-Resume` verifies it again once it answers. |
| `admin service up, redirects to the SAML login`, then a browser window for the new appliance | The INI turned admin SAML on. Sign in at the identity provider. If the IdP refuses the new host, register the new appliance's admin SP metadata there first (section 2.4), then `-Resume`. |
| `admin SAML change: the file carries different metadata for the admin IdP` | The file's admin IdP has another signing key than the appliance's: another identity provider, refused without `-AllowAdminSamlChange`. The same IdP whose copy in the file carries a CA:TRUE signing certificate while the appliance holds the repaired CA:FALSE copy is not refused: the import keeps the appliance's own metadata and notes it. |
| `the local admin answers although the INI turns admin SAML on` | The first boot is still applying the INI, or the appliance rejected the IdP metadata (a CA:TRUE signing certificate, UAG-14582) and admin SAML stayed off. The verification runs with the local admin; check the Admin UI afterwards. |
| `[FAILED] 3. release: uagVersion '26.09.0' is not 26.09.1: the release is the one expected and its patch level is not (patch 0, expected 1)` | The appliance answering runs the release before the patch, while the OVA of the row, or `-ExpectRelease`, names the patch release (0.11.1; before, both read as release 26.09 and the check passed). After a deployment: the OVA deployed is not the one the row names, or another appliance answers at this address. In a `Verify` run: this appliance has not been upgraded yet, or the INI of the row still names the OVA of another patch level (pass `-ExpectRelease`). |
| `[FAILED] 5. quiesce mode: quiesceMode=false, intended true` in a `-Mode Verify` of a fleet in service | The INI of the row says `quiesceMode=true`, which is how the appliance boots, and the appliance has been put into service since. Not a fault of the appliance. Add `-InService` (0.11.2): the run then expects every appliance in service (Step 2). |
| `[FAILED] 5. quiesce mode: quiesceMode=true, intended false` with `-InService` | The appliance is still quiesced, so out of the load balancer's pool. For an appliance a `Deploy` run created: resume the run with `-IntoService` (Step 3). |
| `[FAILED] into service, <vm>: the appliance is not in service: ...` | `-IntoService`: the appliance was verified, and its way into service failed. The text names the cause: the health URL did not answer 200 within `-CutoverWaitSeconds` (TCP 443 to the Internet address filtered from this machine, or a status still settling: raise the limit), or the quiesce read or write was refused. `verify/<Name>/service/into-service.txt` has the lines. Fix the cause and resume: the row goes on at this step. An appliance un-quiesced before the failure stays un-quiesced. |
| `[FAILED] into service, <vm>: un-quiesced, 200 on the health URL, and then: <check>` | The appliance is in service and one of the seven checks failed afterwards (a service not RUNNING on two reads, usually). The script leaves the appliance in service and reports; `verify/<Name>/service/checks.json` has every check. Look at the appliance, then resume: the checks run again. |
| `edge services not yet: VIEW=not reported (waiting up to 600 s)` | Normal after a first boot: the services are up before the stats document lists them, by a minute or more. The check waits up to `-ServiceWaitMinutes`; the detail then says `reported after <n> s`. |
| `edge services reported, then TUNNEL_GATEWAY=not reported on the next read; the pair starts over` | Normal after an import: the Tunnel Gateway re-registers with the UEM console and leaves the stats document for a while. The check keeps polling inside the window and passes on the next two good reads; the detail says `dropped out once between reads and came back`. A service still missing at the end of the window fails the check: look at the appliance's Admin UI or its log bundle (`esmanager.log`). |
| `[FAILED] 4. edge services: not RUNNING on both reads ... after waiting 600 s of 600` | A service never reported RUNNING within the window. Open the Admin UI of the new appliance; `esmanager.log` in its log bundle says why the service did not start (a back end it cannot reach, usually). `-Resume` verifies again. |
| `2 legacy key(s) the appliance no longer stores ([General] tls11Enabled, [General] ssl30Enabled)` in check 7 | Informational. 26.09 has neither setting; the module still writes both from the INI and the appliance drops them. Remove the two keys from the INI when convenient. |
| `[SAMLServiceProviderMetadata] spName1: INI '<name>', appliance <absent> ... UAGW00384` in check 7 | The appliance stored no service-provider metadata of this name: the file the section pointed at was not SP metadata (the identity provider's metadata by mistake, usually), and the first boot logged `UAGW00384: Failed to put the service provider metadata`. Remove the section, or point it at the service provider's own metadata (an `SPSSODescriptor`). |
| `[FAILED] 6. health URL: ... answered 0` or a connection error | TCP 443 to the Internet interface is filtered from the deploying machine, or `healthCheckUrl` points elsewhere. The check needs the same path the load balancer uses. |
| `[FAILED] 1. VM in vCenter: ambiguous: <n> VMs are named '<vm>' in vCenter <host> (<id> <state>, ...); the VM of this appliance goes to <folder>, and <k> of them are listed for this folder. Where each sits is for vCenter to show (vcenter.json lists them)` | Several VMs carry the name, and neither the record of the run nor the folder tells which one is the appliance (since 0.11.7; up to 0.11.6 two VMs of the name always failed here). `vcenter.json` names each VM; check in vCenter which one is the appliance. In `-Mode Verify` a column `[General] folder` naming the folder of the appliance tells them apart. Never rename a VM for this alone: its name is unique in its own folder. |
| `[FAILED] 1. VM in vCenter: the VM this run identified after its launch (<id>, '<name>') is no longer in vCenter <host>` (or `... under its id, and <n> VMs carry the name '<vm>' now (...): check in vCenter whether one of them is this VM registered again`) | 0.11.7: the VM the first proof recorded is gone from vCenter, or was registered again under a new id. Check in vCenter, then `-Resume`. |
| `[FAILED] 1. VM in vCenter: not told apart: the only VM named '<vm>' (<id>) is powered on and not listed for the folder the new VM goes to (the folder may have been renamed or moved since the launch) in vCenter <host> (<id> <state>). Where it sits is for vCenter to show (vcenter.json lists it)` | 0.11.7: one VM carries the name and runs, but vCenter does not list it for the folder the INI names, so the script cannot say it is the VM of this deployment. Usually the folder was renamed or moved after the launch, or the VM was moved out of it. Check in vCenter where the VM sits; put the folder back, or correct `[General] folder` (or its column), then `-Resume`. |
| `the prepared INI of <Name> is missing (<path>): ...`, or `the INI the child would deploy from (<path>) names [General] <key> ..., and the checks of this run judged ...: it changed after the plan was made, so nothing is launched` (also for another vCenter or datacenter in `[General] target`) | 0.11.7: the INI handed to the child is not the one the checks of the run judged. Nothing was launched; in place the old VM was powered on again. Run the dry run again, or `-Resume`. |
| `[FAILED] 1. VM in vCenter: not run: the vCenter login to <host> was refused once before the checks and is not tried again for this row (...)` | `Verify` logs in once per vCenter, before the first appliance; the login was refused, so no row asks again. Check the credential and run again. |
| `[FAILED] 7. configuration against the INI: ...` with a list of keys | The appliance applied something else: a key the module renames or drops, a value the appliance normalizes, or an INI edited after the deploy. `verify/<Name>/config-check.json` holds every key with the expected and the actual value. |
| `[not run] 7. configuration against the INI: not compared after an import (the live configuration is the export's; the import's read-back is its comparison)` (or `... not compared again (the first verification of this row compared it, and nothing was imported since)`) in the second verification of a cycle | Expected, not a failure. The second verification leaves check 7 out on purpose and says why (section 8). |
| `[FAILED] <vm>: exit code 1`, then `Its transcript says:` and one to four lines | The child failed in a window of its own, and the window is gone. The lines are the ones of its transcript naming an error (of its last 60 lines, the last four at most). They are OVF Tool's or `uagdeploy.ps1`'s own words: read them for the cause, then open the transcript the `What failed` section names (`deploy/<Name>/<vm>.transcript.txt`) for the rest. No such lines appear when the transcript names no error. |

### 13.6 Import and the cycle

| What the console says | Meaning and action |
|---|---|
| `an earlier backup of this row in this run folder is kept as it is: it holds the appliance before the first import attempt, and a rollback reads it; this backup goes to retry-<time>/ inside it` | Not an error (0.11.6). The import of this row runs a second time in this run folder, for example on a resume after a PUT with no readable answer. The first backup under `import/<Name>/backup/` is the appliance as it was before any import of this run, and it stays as it is; the new backup goes to the folder `retry-<time>/` inside it. A rollback with `-Mode Import -FromRun <this run folder>` reads the first backup. Nothing to do. |
| `[note] the import after the deployment sets <n> of the <m> setting(s) compared to the value of the old appliance, in place of the value of the INI:` followed by one line per key | Information, printed right after the export of a row in a cycle with `-ImportAfterDeploy`. The INI and the old appliance disagree on these settings, and the import makes the old appliance win (section 9.5). Nothing is refused. To keep a value of the INI: change it on the old appliance before the cycle, on the new one after it, or run without `-ImportAfterDeploy`. Every key is in `import/<Name>/overwrite-preview.json`. |
| `the import after the deployment: the INI of the replacement and the export agree on the <n> setting(s) compared, so the import changes none of them` | Information: the INI and the old appliance say the same for every setting compared. |
| `[note] what the import will overwrite could not be listed for <Name>: ...` | The list could not be made (the export of the row was not readable as settings). The row goes on; the import itself reads the export again and decides. |
| `the replacement reuses ip0 ... of the running appliance` | A side-by-side cycle keeps both appliances up; give the replacement its own addresses, or replace in place with `-InPlace` (section 9.2). Since 0.11.22 an address counts on whatever interface: the management address of the old appliance used as the Internet address of the new one is refused too. |
| `[warn] an address in use is expected with -InPlace: the appliance being replaced holds it until its shutdown, after which the addresses are probed again` under the `Address probes` table | Informational with `-InPlace`: the dry run cannot tell the old appliance from another host; the apply probes again after the power-off. The table lists each address with what answers on it. |
| `'<old>' is still powered on after <n> s. Force a hard power-off? (yes/no):` (or `... is still powered on: the guest shutdown was refused. Force a hard power-off? (yes/no):`) | The guest did not shut down, and the script asks before cutting the power (section 9.9). `yes` powers the VM off and the row goes on; `no` powers nothing off and fails the row at its shutdown (after a refused guest shutdown the VM keeps running; after an accepted one the guest may still finish, and the row then reads action needed). Look at the VM in the vSphere Client first when in doubt; the question waits. |
| `[FAILED] shutdown: shutdown declined: '<old>' left powered on: the hard power-off was declined at the question (-ForcePowerOff allows it without a question). Nothing is deployed for this row and the old appliance keeps serving` | The answer was no, after vCenter had refused the guest shutdown (nothing was started). The old appliance runs and serves; a rename was taken back. Shut the VM down by hand or find why its guest does not answer (VMware Tools), then `-Resume`. |
| `[FAILED] shutdown: shutdown declined: '<old>' left powered on: no console to ask for the hard power-off; -ForcePowerOff allows it without a question. ...` (or `... -NoGuide asks no question before a hard power-off; ...`) | An unattended run met a VM whose guest shutdown vCenter refused, and nobody could be asked. The old appliance keeps serving. Resume in a console to be asked, or resume with `-ForcePowerOff` to allow the hard power-off. |
| `[FAILED] shutdown: shutdown declined: '<old>' no hard power-off: ... The guest shutdown requested <n> s ago was accepted and may still complete: the VM may power off by itself. Nothing is deployed for this row`, then `[action needed] a guest shutdown was requested for the old VM '<old>' (<id>) and may still complete ...` | The hard power-off was declined (the answer no, or nobody to ask) after vCenter had accepted the guest shutdown. The guest may yet power the VM off, so the script does not call the appliance serving: the row reads action needed and the run stops after its block. Look at the VM in vCenter. Still on after a few minutes: find why the guest does not finish, then `-Resume` (in a console, or with `-ForcePowerOff`). Off: power it on by hand to serve again, or `-Resume`, which finds it off and goes on with the deploy. |
| `[FAILED] shutdown: '<old>' did not power off (...)` | Neither the guest shutdown nor the confirmed hard power-off powered the VM off within the windows. Look at the VM in vCenter, shut it down by hand, then `-Resume`: the step reads the live power state and goes on. When vCenter had accepted the guest shutdown, the line ends `Nothing is deployed for this row` and an `[action needed]` line follows: the guest may still power the VM off. |
| `[FAILED] shutdown: the shutdown of '<old>' ended in an error (<reason>); the VM reads <state> now. Nothing is deployed for this row`, then `[action needed] the shutdown of the old VM '<old>' (<id>) ended in an error and a guest shutdown may have been requested ...` | The call to vCenter failed (an expired session, vCenter unreachable) and the power state was read again. The VM may still power off by itself, so the row reads action needed. Check it in vCenter; when it is off, power it on by hand, or `-Resume`. |
| `[FAILED] shutdown: the shutdown of '<old>' ended in an error (<reason>); the VM reads POWERED_OFF now`, then `[action needed] the old VM '<old>' (<id>) is powered off and nothing is deployed for this row (...). Power it on in vCenter by hand, then -Resume (the shutdown runs again)` | The VM went off, but the step did not end cleanly, so nothing was deployed. The old appliance is down: power it on in vCenter to serve again, then `-Resume`. |
| `[not shut down] not shut down: <row>'s child timed out during the drain of '<old>'; no further launch in this block, so the old appliance keeps serving; -Resume launches it` | A sibling's window outlived `-ChildTimeoutMinutes` while this row drained. The old appliance was not shut down and its drain quiesce was taken back. Once the timed-out window has ended, `-Resume` goes on. |
| `[note] the run folder was written by <version>, before the question of the hard power-off: this resume keeps the automatic hard stop the run started with, as with -ForcePowerOff` | A run started with 0.9.0 or earlier is resumed with 0.10.0 or later. It keeps the rule it was started under. Not an error. |
| `[FAILED] rename: <reason>; nothing was shut down and the old appliance keeps serving` | The rename of `-RenameOld` did not happen: no vCenter credential in the run, the suffixed name taken meanwhile, or vCenter refused (`vCenter refused Login: ...`, `vCenter refused Rename_Task: ...`). The row stopped before any downtime. Fix the cause (the right to rename a VM, section 7.3) and `-Resume`. |
| `<id>: still '<name>' <n> s after the rename request, '<new>' expected. The rename task may have failed in vCenter (...): check the tasks of the VM in vCenter` | vCenter accepted the rename request, but the new name did not read back within 60 seconds. vCenter runs a rename as a task: its Tasks view of the VM says why it failed (a name already taken in the VM's folder, a missing right). The row stopped before any downtime. |
| `[FAILED] <vm>: not launched: a VM named '<vm>' exists in vCenter <host> (<id> <state>); uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. ...` | The guard before the launch (section 9.2): a VM the plan did not name holds the replacement's name, so nothing was launched and the old VM was powered on again. Rename or remove the VM in the way, or use `-RenameOld` when it is the old VM itself, or pass `-AllowOverwrite` to let ovftool delete it; then `-Resume`. Since 0.11.6 the switch holds only for a VM which is powered off, the old VM of the row and the VM a restore of the row recorded: with it the line goes on `It is not powered off, and it is neither the old VM of this row nor the VM an earlier attempt of this row left: no switch lets OVF Tool replace such a VM, -AllowOverwrite included. Power it off in vCenter first (-AllowOverwrite then replaces it), or rename or remove it; then -Resume`. In a run with `-RenameOld` the line names no switch: `It is not a VM this run made or was told to replace: rename or remove it in vCenter; then -Resume`, or, for the old VM itself, `It is the VM of the appliance being replaced: its name was not freed. Give the replacement another name in the INI, or rename the old VM in vCenter; then -Resume`. |
| `[not shut down] not shut down: the guard before the launch would stop '<vm>' (a VM holds its name), so the old appliance '<old>' keeps serving`, then `[FAILED] <vm>: not launched: ... Seen before the shutdown of the old appliance, which was not shut down and keeps serving` | 0.11.6, in place: the shutdown step asked the question of the guard first, and a VM holds the name of the new VM which the guard would not let OVF Tool replace. The old appliance was neither drained nor shut down, and serves as before; a rename of `-RenameOld` was taken back (the first line then ends `; the old VM carries its own name '<name>' again`). The row reads `failed` at `guard`, its shutdown `skipped`. The middle of the second line says what to do, as in the row above: rename, remove or power off the VM in the way, then `-Resume`. Nothing was launched and nothing was powered. |
| `not launched: the name '<vm>' could not be looked up in vCenter before the launch (...)` | The guard could not ask vCenter (the session failed, no credential). It stops the row instead of risking a deletion; the old VM is powered on again. Check vCenter and `-Resume`. |
| `not launched: the VM folder '<folder>' the new VM goes to ([General] folder) is no longer in datacenter '<dc>' of vCenter <host>, so OVF Tool would stop at the deployment. Create the folder again or correct [General] folder, then -Resume` | 0.11.7: the folder was removed or renamed since the dry run. Nothing was launched; in place the old VM was powered on again. |
| `the name '<vm>' is judged on the whole vCenter before the launch: the path of <folder> leads to the folder <id> now, not to the folder the dry run judged (<id>): renamed or moved since`, then possibly `not launched: a VM named '<vm>' exists in vCenter <host> (...); ... The dry run found it outside the folder the new VM goes to and kept it: the folder could not be confirmed (see above) ...` | 0.11.7: the folder changed between the dry run and the launch, so the guard judged the name on the whole vCenter. A VM of the name elsewhere then stops the launch. Check in vCenter where the folder and the VM sit, then `-Resume`. |
| `[FAILED] untouched: the VMs of the name '<vm>' kept outside the folder the new VM went to (<folder>) did not stay as they were after the child: <id> is no longer in vCenter ... OVF Tool may replace a VM of the name outside its --vmFolder after all, so no later launch and no later shutdown of this run takes place ...` (or `could not be read in vCenter after the child (...; 6 tries)`) | 0.11.7: a VM of the name in another folder, which the run promised to leave alone, is gone, changed (power state or name) or could not be read after the child. No later row is launched or shut down (`[not launched] <vm>: a VM kept outside the folder of an earlier new VM is gone, changed or not readable; -Resume launches it`); the row's own chain goes on; the exit code is 1. Check the tasks and events of vCenter: removed or changed by hand, `-Resume` (it judges every name on the whole vCenter); removed by OVF Tool, the reading of section 6 does not hold: stop, report it, and give each new VM a name no other VM of vCenter carries. |
| `    the VMs of the name '<vm>' kept outside the folder the new VM went to (<folder>) are still in vCenter as they were before the launch (<ids>)` | 0.11.7: the step `untouched` passed. Each such line is one more live proof of the reading of section 6. |
| `[action needed] the replacement cannot be told apart: <n> VMs are named '<vm>' (...) and one of them is powered on, while the old VM '<old>' (<id>) is powered off. Nothing is powered by the script, so two appliances never answer on one address. ...` | 0.11.7, in place: the restore found several VMs under the replacement's name and could not tell which is the replacement, and one of them runs. Check in vCenter: to roll back, power the replacement off, then the old VM on; to go on, fix the cause and `-Resume`. |
| `[action needed] the replacement cannot be told apart: the only VM named '<vm>' (<id>) is powered on and not listed for the folder the new VM goes to (the folder may have been renamed or moved since the launch), while the old VM '<old>' (<id>) is powered off. Nothing is powered by the script, so two appliances never answer on one address. ...` | 0.11.7, in place: the restore found one running VM of the replacement's name outside the folder the replacement went to, so it may be the replacement in a folder renamed or moved since the launch. The old VM is left off and nothing is powered. Check in vCenter: to roll back, power the running VM off when it is the replacement, then the old VM on; to go on, fix the cause and `-Resume`. |
| `[action needed] another host answers on <address> ...; the replacement cannot be told apart: the only VM named '<vm>' (<id>) is powered on and not listed for the folder the new VM goes to ...` | 0.11.7, in place, on a resume: the old VM is off, its addresses answer, and a VM of the replacement's name runs outside the folder the replacement went to. It may be the replacement in a folder renamed or moved since the launch, so the old VM is not powered on beside it. Check in vCenter which VM is the replacement: to roll back, power it off, then the old VM on; to go on, fix the cause and `-Resume`. |
| `[restored] '<name>' powered on again and renamed back from '<name>-old' (...); -Resume renames it, shuts it down again and deploys` | With `-RenameOld`, the deploy failed and the script put the old VM back completely: powered on, under its own name. The old appliance serves again. Fix the cause, then `-Resume`. |
| `[action needed] the old VM (<id>) is powered on again and serves, but keeps its suffixed name '<name>-old': ... Its own name is '<name>'. -Resume goes on from here ...` | With `-RenameOld`, the deploy failed and left a half-made VM under the old name, so the old VM could not take its name back. It serves under the suffixed name. Either `-Resume` (the resume replaces the half-made VM), or stop here: remove the half-made VM and rename the old one back in the vSphere Client. |
| `<fqdn> boots quiesced from the drain; waiting for its admin API to set quiesceMode back to false`, then `<fqdn>: quiesceMode set back to false after <n> s (the appliance serves again)` | With `-DrainSeconds`, the old appliance was quiesced before its shutdown; powered on again by a restore it comes up still quiesced. Since 0.10.1 the script waits for its admin API (up to `-BootTimeoutMinutes`), checks the appliance answering is the old one, and puts it back in service by itself (section 9.2). Nothing to do. On an `AuthMode SAML` row the run's browser session may be refused after the reboot; the row then reads action needed (next rows). |
| `<fqdn> boots quiesced from the drain: the un-quiesce is pending, once the steps in progress are over and its admin API answers (...)`, later `the un-quiesce left pending by the restore: waiting for the admin API of <fqdn>` | A block run: every old VM to restore is powered on first, and the waits for the admin APIs follow, so one slow appliance never keeps another one powered off. When another row's chain is waiting, the un-quiesce runs once its step has ended. Nothing to do while the run goes on. If the run ends first, un-quiesce the appliance in its Admin UI once it is up. |
| `[action needed] <fqdn> is still quiesced from the drain, out of the load balancer's pool (<reason>): un-quiesce it in the Admin UI once it is up` | The script could not set quiesceMode back after the restore. The reasons: the admin API did not answer in time; the login was refused (never sent twice); `no SAML session for <Name> in this run (the old appliance was not up when the run signed in)`; `the appliance answering at <address> is not the old appliance (...); nothing was changed on it`; or `no identity of the old appliance was recorded at its export`. Un-quiesce it in its Admin UI (System Configuration) so it serves again; in the identity case, first find which appliance answers at the address. The row reads action needed, so the run stops after its block. An appliance quiesced before the drain started (`quiesceMode already true`) is never un-quiesced by the script: the line `may still be quiesced from the drain` then reminds the administrator. |
| `[action needed] <fqdn> is still quiesced by the drain, out of the load balancer's pool: un-quiesce it in the Admin UI (<reason>)` | The shutdown step failed with the old appliance still up, and the script could not take its drain quiesce back. The appliance runs but takes no traffic: un-quiesce it in its Admin UI. The row reads action needed. |
| `[FAILED] shutdown: another host answers on <ip> (...); the old appliance was powered on again` | After the power-off an address still answered, so another machine holds it. The old appliance is back in service; find the other host before the next attempt. |
| `[action needed] <fqdn> was quiesced for the drain and boots quiesced, out of the load balancer's pool; another host answers on its addresses, so the run does not log in there: ...` | After a busy address the old appliance was powered on again, still quiesced from the drain. The run never sends the admin password to an address another host answers on, so it does not un-quiesce it. Find the other host and clear the conflict, then un-quiesce the appliance in its Admin UI, or `-Resume` (the shutdown runs again). |
| `[FAILED] shutdown: another host answers on <ip> (...); the old appliance could NOT be powered on again (...)`, then `[action needed] the old VM '<old>' (<id>) is powered off and could not be powered on again ...` | As above, but vCenter did not power the old VM on again: the old appliance is down, and with `-RenameOld` the VM still carries its suffixed name (the line names both). Power the VM on in the vSphere Client; or find the other host, free the address and `-Resume` (the run finds the VM by its id). The row reads action needed, so the run stops after its block even with `-ContinueOnError`. |
| `[restored] '<old>' powered on again (the replacement is absent); -Resume shuts it down again and deploys` | The deploy failed before the replacement was powered on (read `deploy/<Name>/`), or the replacement was no longer on at its verification; the old appliance serves again within a few minutes. In the second case the deploy step reads `set back by the restore: ...` in the state file. Fix the cause, then `-Resume`. A VM the failed child left under the replacement's name is replaced by the redeploy: the resume's pre-flight names it with `[warn] ... it is the VM left by the earlier attempt of this run ... ovftool --overwrite replaces the VM of the earlier attempt` and needs no `-AllowOverwrite`. Since 0.11.6 only the VM this restore recorded passes so, and only when the run folder shows the launch of the child (a child which could not even be started leaves none): any other VM under the name is judged as in a fresh run. |
| `[action needed] both VMs exist: '<new>' is powered on (its verification failed) and '<old>' is powered off ...` | The script never powers the old VM on while the new one is on. Either roll back by hand (power the new VM off, then the old one on) or fix the cause and `-Resume` (the verification runs again). |
| `[FAILED] <vm>: the replacement '<new>' (<id>) is <state>` (or `is not in vCenter <host>`) `and the old VM '<old>' (<id>) is <state>: ... so nothing is verified or imported there. The deploy step is set back: -Resume runs the shutdown and the child again ...` | In place, the check before the verification (section 9.2): the replacement is off or gone. Nothing was sent to the addresses. An old VM found off is powered on again; one found on is left as it is (`[restored] '<old>' is powered on already ...`). `-Resume` shuts the old VM down again and deploys. |
| `[action needed] the replacement '<new>' (<id>) is POWERED_ON and the old VM '<old>' (<id>) is <state>: either appliance may answer at <address>, so nothing is verified or imported there. Nothing is powered by the script. ...` | Both VMs run. The script cannot know which one should serve, so it changes nothing. To go on with the replacement: power the old VM off in vCenter, then `-Resume`. To roll back: power the replacement off in vCenter, then `-Resume` (it sets the deploy step back; the `-Resume` after it deploys again). |
| `[action needed] the VMs could not be looked up in vCenter after <n> tries (...); nothing was changed. ...` or `... in vCenter: the login was refused, so it is not sent again (...)` | vCenter did not answer the check before the verification, three times, or it refused the login (sent once only: a refused login counts against the account). Nothing of the row was changed. Check vCenter and the credential, look at both VMs, then `-Resume`: the check runs again. |
| `<fqdn>: no quiesce before the shutdown (quiesceMode could not be read, so the run does not change it)` | With `-DrainSeconds`, the appliance's quiesce state could not be read, so the script sent no quiesce and waits for no 503: a state it did not set is a state it would not take back. The shutdown follows without the drain. |
| `[FAILED] <vm>: the export of <name> has admin SAML off and the INI of its replacement '<vm>' turns it on` (or `has admin SAML on and the INI ... leaves it off`) `... Refused here, before anything is changed ...` | A cycle with `-ImportAfterDeploy`: the import would turn admin SAML on or off on the replacement, which it refuses without `-AllowAdminSamlChange` (section 10). The row stops before the rename and the shutdown; the old appliance keeps serving. Give `-AllowAdminSamlChange` on a `-Resume` after reading section 10, or make the INI agree with the appliance being replaced and start a new run. |
| `the old VM '<old>' (<id>) no longer exists (deleted by ovftool --overwrite under the same name)` | The same-name case with `-AllowOverwrite`: the rollback is the export with the previous OVA, or `-Resume` deploys the replacement again. |
| `the old VM '<old>' (<id>) is no longer in vCenter (nothing of this run deletes a VM there; the tasks and events of vCenter name who removed it)`, or `... sat outside the folder of its replacement under the same name and is no longer in vCenter: OVF Tool may replace a VM of the name outside its --vmFolder after all (NOT-YET-PROVEN.md, 117-1), or it was removed by hand ...` | 0.11.7: the old VM is gone, and the run did not tell OVF Tool to replace it. Check the tasks and events of vCenter. The rollback is the export with the previous OVA, or `-Resume` deploys the replacement again. |
| `into service: un-quiesce <new> and require 200 on ... (in place: the old VM '<old>' stays powered off)`, then `[done] <Name>: in service ...` | The in-place finish; the old VM is the rollback until it is deleted by hand. |
| `[FAILED] <name> at step 'identity'` | The file is another appliance's export. Right for a rollback into the same appliance; for a rebuilt appliance pass `-AllowCrossAppliance` after reading section 10. Since 0.11.22 the row fails here too with `the file cannot be matched to this appliance (nothing to compare: uagName, ip0 and ip1 are blank in the file and on the appliance)`: make sure by hand whose export it is; the same switch lifts it. |
| `[FAILED] <name> at step 'admin-saml'` | The file would turn admin SAML on or change its IdP. Read section 10; `-AllowAdminSamlChange` accepts it, with the console at hand. |
| `<name>: the import changes what the appliance presents to the identity provider of its admin login: ...` (`spEntityId`, `signAuthNRequestWithAdminCert`) | A warning, since 0.11.22. The file changes how the appliance names itself to the identity provider, or which certificate signs its requests. When the identity provider does not accept the new value, the next admin sign-in fails. Check the two values there before the import; prove the login from a second browser right after it, with the console at hand (section 10). |
| `admin SAML change: the file turns admin SAML off while the appliance has it on (IdP '<id>'): ... Pass -AllowAdminSamlChange to accept it. Appliance unchanged.` | Since 0.10.1 the guard works in both directions, in `Import` and in the import of a `Cycle`. With admin SAML off, the administrators need the local admin, which the appliance may hold disabled. Check the local admin login first, then pass `-AllowAdminSamlChange`. |
| `a local admin session does not open after admin SAML was turned off: ...` or `admin SAML is off after this import and no local admin credential was given to prove the local admin login: ...` | The import turned admin SAML off, and the local admin login is not proven. Sign in to the Admin UI at once and enable the local admin; the appliance console holds the recovery (`adminpwd`, `adminreset --help`). |
| `[resume] the PUT of this import was accepted earlier in this run (...): it is not sent again; the import goes on at the settle poll and the read-back. ...` | Not an error. The run was interrupted after the appliance accepted the configuration; the resume finishes the import without a second PUT. |
| `... The PUT got no answer the script could read (a time limit, a lost or refused connection): the appliance may hold the file, or not.` at the end of the detail of a failed `import` step (`results.csv`, `Reason:` of `What failed`) | 0.11.6: the PUT of the configuration was sent, or tried, and no answer came back which the script could read. Whether the appliance took the file is not known. Look at the appliance in its Admin UI, then resume: the import runs again from its start, and the first backup under `import/<Name>/backup/` stays the rollback (Step 4). A refusal with an HTTP status (4xx, 5xx, a redirect) is an answer and does not bring this sentence. |
| `[note] the PUT of this import got no answer the script could read (a time limit, a lost or refused connection), and the file turns admin SAML on: the next resume signs in to the new appliance with its local admin first and, when the appliance refuses it, through the browser.` in a cycle | 0.11.6: the same, in the import of a cycle, for a file which turns admin SAML on (`-AllowAdminSamlChange`). Had the appliance taken the file, its local admin would be off. The state file records the case, and the next resume finds out: the local admin first, the browser after a refusal. Resume at a console, since the browser sign-in may follow. |
| `[note] the local admin sign-in to <target> was refused. The PUT of an earlier import of this row to this appliance got no answer the script could read (a time limit, a lost or refused connection), and the file of the import turns admin SAML on: the appliance may hold it, so the browser sign-in is opened in its place.` on a resume | 0.11.6: the case of the row above, on the resume. The appliance refused its local admin, so it most likely took the file and runs with admin SAML on. Sign in at the identity provider when the browser opens; the script records the admin login as SAML from here on. |
| `[warn] side read failed, its part is missing from this backup: GET /rest/<path>: <reason>` | An export or a pre-import backup could not read one side part (the `ssh*` keys, an auth-method object, a metadata document) for a reason other than "not found". The rest of the backup is saved and the row detail names the part. Since 0.11.22 the line stands in `errors.log` too, and with `-SaveBaseline` the baseline before is kept and the part is named. An import which would overwrite the part, and a cycle which needs it, stop instead. Check the appliance and run the export again when the part matters. |
| `[warn] the appliance answered HTTP 200 with hasErrorHappened=true and no message; it applies the body section by section and refused at least one section (its admin.log names it: UAGW00384 lines); the read-back decides` | The appliance kept one section as it was (seen: a Kerberos realm it already holds, `UAGE00052 Cannot create a duplicate Realm`; since 0.8.8 such a realm is left out of the body before the PUT). The settle poll and the read-back follow; the result is `Imported` when the read-back equals the file, `ImportedWithDifferences` otherwise. The admin.log of the appliance (log bundle) names the section. |
| `Kerberos realm 'X' is already on the appliance with the same settings; left out of the body` | Normal in a cycle: the INI created the realm at first boot and the export carries it too. Nothing to do. |
| `[warn] Kerberos realm 'X' is already on the appliance with other settings (kdcTimeout); left out of the body` | The file and the appliance disagree on a realm. An import cannot change a stored realm; change it in the Admin UI (Advanced Settings, Realm Settings) or delete it there first and import again. The read-back lists the difference and the row ends as `ImportedWithDifferences`. |
| `ImportedWithDifferences` | The read-back differs from the file; `import/<Name>/<Name>.diff.txt` lists the paths. Review before any cut-over; `-Resume` continues at the second verification without importing again (the resume after the review is the go-ahead). In place, to import again instead, run `-Mode Import -FromRun <the cycle run> -Only <Name> -Apply` first. **Never side by side:** the `Fqdn` of the row is the old appliance there, so the command would write to the appliance still serving. Correct the differences in the Admin UI of the new appliance, then `-Resume`. |
| `N key(s) the appliance added with their defaults, absent from the file` | A note, not a difference: the new appliance runs a newer release with settings the exported one did not have (seen: the two Horizon `lbm*ProxyPattern` keys of 26.09 after a 26.06 export). Nothing of the file was lost; the row goes on. Since 0.11.22 a setting the appliance held before an `Import` is not such a note: the next line. In a cycle a note of its own lists what the new appliance held (the defaults of its release, the settings of its INI). |
| `... (kept from before the import, absent from the file)` in the list of differences, and the row reads `ImportedWithDifferences` | Since 0.11.22, in `Import`. The appliance held a setting the file does not hold (set after the export was made, or a default of a newer release), and an import does not remove it. So the appliance is not what the file says. Read the list in `import/<Name>/<Name>.diff.txt`, and take the setting out in the Admin UI when it should be gone. |
| `in progress when the run stopped: the appliance may have been changed; its backup is under import/<Name>/backup` | Since 0.11.22. The run was stopped while the configuration was being sent. The appliance may hold all of it, a part, or nothing. Look at the appliance in its Admin UI, then `-Resume`. When the detail says the appliance accepted the PUT, it is not sent again; otherwise the import of the row runs again from its start and overwrites what was changed by hand meanwhile. The first backup stays the rollback, the one of the resume goes into a folder of its own inside it (Step 4). |
| `ImportedNotSettled` | The edge services did not all report RUNNING within `-SettleTimeoutMinutes`. Check the appliance's Admin UI; a service whose back end is unreachable never settles. |
| `the new appliance did not answer 200 ... the old appliance was left active` | The cut-over stopped before quiescing the old appliance. Check the new appliance's health URL and the load balancer, raise `-CutoverWaitSeconds`, then `-Resume`. Since 0.11.6 the URL is the `healthCheckUrl` the new appliance holds, on its own `ip0`: of a full URL only the path and query (next row). |
| `[note] healthCheckUrl read from the new appliance ('<setting>', probed as <url>) is a full URL: a cycle judges each appliance on its own address, so only the path and query of the setting are probed, on the ip0 of the appliance; the host the setting names is not probed` (or `... read from the export of the old appliance ...`, or both joined by `and from`) | 0.11.6: the `healthCheckUrl` of the appliance names a whole URL, a host included (a virtual address of the load balancer, for example). A cycle judges each appliance on its own address, so it probes the path and query of the setting on the `ip0` of the appliance, never the host the setting names: probed as written, after an import one URL would have stood for both appliances. Nothing to do when the appliance answers there. How an appliance itself takes a full URL in this setting has not been seen in a lab; check the monitor of the pool. The note is kept in `verify/<Name>/cutover.txt` and `run.log`; in the drain of an in-place cycle it stands among the lines of the drain. |
| `cut-over stopped: both appliances would be judged on one URL (<url>); nothing was changed` | 0.11.6: the URLs the cut-over would probe for the new and the old appliance are one URL, so a 200 of the new one and a 503 of the old one could not be told apart. Nothing was changed: the old appliance stays active, the new one as it was. The detail says `The cut-over by quiesce needs an address of its own for each appliance: check ip0 in the INI of the replacement against the ip0 the old appliance reports`. Do as it says. The dry run already refuses a replacement on an address of the old appliance, so this line is the last guard and not expected in a sound run. |
| `old appliance: quiesceMode not read (GET /rest/v1/config/system); not quiesced, so both appliances serve` | 0.11.6: the new appliance answers 200 and is in service, and the quiesce state of the old one could not be read: it did not answer, or it refused the session after the one new sign-in the step allows. No second browser sign-in is opened. The detail starts `the new appliance is in service (200 on <url>)` and ends `A -Resume of the run reads both quiesce states and finishes the cut-over`. Both appliances take traffic until then: resume, and be at the console when the old appliance needs a sign-in. |
| `[FAILED]` at `cutover`: `the new appliance is in service (200 on <url>); the sign-in to the old appliance failed (<why>), so it was not quiesced and both appliances serve (200 on <url>). A -Resume of the run signs in again and finishes the cut-over; it needs no sign-in once the old appliance is quiesced in its Admin UI or powered off` | Since 0.11.22 (before, the row read done). Nobody finished the browser sign-in, or the local admin was refused. Both appliances take traffic. `-Resume` at a console and sign in; or quiesce the old appliance in its Admin UI, or power it off, then `-Resume`: the health URL of the old appliance settles the rest. |
| `[warn] the new appliance is in service (200 on <url>); the old appliance answers neither the sign-in (<why>) nor its health URL <url>, so it is taken as powered off. Check in vCenter: ...` | Since 0.11.22. The row is done. Look in vCenter: an old VM which still runs and which this computer cannot reach is not quiesced and may take traffic. Power it off, or quiesce it in its Admin UI. |
| `traffic moved: the new appliance answers 200, the old one is quiesced (its 503 is not confirmed: no health URL known)` | Not an error. The old appliance reports its quiesce flag, and the script knew no address to read the 503 from. Look at the pool in the load balancer once. |
| `old appliance: the cut-over stopped here (<why>)` | 0.11.6: the new appliance is in service, and a step at the old one failed. The detail says which: the quiesce read failed (the old appliance serves), the quiesce write failed (`whether it took is not known, so check its quiesce state in the Admin UI: unless it is quiesced both appliances serve`), or the old appliance is quiesced and the wait for its 503 failed (`check its quiesce state in the Admin UI`). Look at the old appliance in its Admin UI as the detail says, then `-Resume`: both quiesce states are read again and only what is missing is done. |
| `[note] healthCheckUrl not read from the new appliance (<reason>); /favicon.ico, the default, is probed in place of what could not be read` (or `... from the export of the old appliance (<reason>)`, or both joined by `or from`) before the `into service:` or `cut-over:` line | 0.11.6: a cycle probes the health URL each appliance holds, and this one could not be read: the request to the new appliance failed, or this run holds no readable export of the old one. A reason `HTTP 401, the session was refused; this read does not sign in again` (or `HTTP 302, a redirect, never followed ...`) means the session of the row had run out: this read opens no sign-in of its own, and the one sign-in of the step follows at the read of the quiesce state. The step goes on with `/favicon.ico`, the URL of 0.11.5. When the appliance has a `healthCheckUrl` of its own, check the result by hand at the load balancer. The note is kept in `verify/<Name>/cutover.txt` and `run.log`. |
| `[warn] healthCheckUrl differs: the new appliance holds '<new>', the old appliance '<old>' (its export of this run). A load balancer probes one URL on every member of its pool, while the cut-over judges each appliance on its own: give both the same setting, or check the monitor of the pool` before the `cut-over:` line (in place, before the `into service:` line: `... the appliance it replaces held '<old>' (its export of this run). The load balancer keeps probing these addresses on the URL its monitor names, while the way into service is judged on the URL of the new appliance: give the new appliance the setting of the old one, or check the monitor of the pool`; an appliance with no setting reads `no setting (the default, /favicon.ico)`) | 0.11.6: the two appliances hold different `healthCheckUrl` settings. They are compared by the path each names, letter case kept, and only when both were read. A warning, never a stop: the step goes on. The script judges each appliance on its own URL, while the load balancer asks one URL of every member of its pool, so an appliance may answer the script and not the load balancer. This comes up, for example, when the INI of the new appliance sets another `healthCheckUrl` than the old appliance holds and the cycle runs without `-ImportAfterDeploy`. Give both the same setting (`healthCheckUrl=` under `[General]` of the INI, a workbook column `[General] healthCheckUrl`, or the Admin UI), or check which URL the monitor of the pool asks. The line is kept in `verify/<Name>/cutover.txt`, `run.log` and `errors.log`. |
| `<fqdn>: healthCheckUrl not read from the export of the old appliance (<reason>); /favicon.ico, the default, is probed in place of what could not be read` among the lines of the drain | The same, for the 503 the drain awaits before an in-place shutdown (`-DrainSeconds`). |
| `[warn] the export of <Name> has admin SAML on and the INI of its replacement '<vm>' leaves it off: the import (-ImportAfterDeploy -AllowAdminSamlChange) turns admin SAML on on the replacement, so the run signs in to it through a browser at its second verification; with no console the sign-in cannot open, so the row stops there, the old appliance still serving, until a -Resume of the run at a console signs in. The run is not refused: a row stopped so stops the run at the end of its block unless -ContinueOnError` right after the export of a row (in place `..., its old VM shut down by then and its addresses out of service, ...`, or `... its addresses served by the replacement (it boots in service), ...`) | 0.11.6: a cycle with no console whose import turns admin SAML on on the new appliance. After such an import the local admin of the new appliance is off, so every later step signs in through a browser, and with no console no browser can open. Nothing is refused: the row is deployed and imported into, then stops at its second verification. `-Resume <run folder> -Apply` at a console signs in and finishes the row. The line is in `errors.log` and `run.log` too. To avoid the stop, run the cycle at a console. |
| `[FAILED] import: no export of <Name> in this run folder` in a cycle | The export files of the row are gone from the run folder (moved or deleted by hand). The import of a cycle reads the export of the old appliance and nothing else. Since 0.11.6 it never falls back to `import/<Name>/backup/`, the backup an earlier import attempt made of the new appliance: importing it would only have put the new appliance's own configuration back. Nothing was imported. Put the files back under `export/<Name>/` of the run folder, then `-Resume`. |
| `[ignored] -NoCertificates: an Export switch.` (or `-NoIni`, `-NoSamlMetadata`, `-SamlSpHostName`) in an `Import` | Not an error. The switch shapes an export only. Since 0.11.6 it has no effect on the pre-change backup of an import either: the backup is the complete export, the rollback (Step 4). |
| `overall status still QUIESCE at the end of the window (advisory ...)` | The flag changed but the status word lagged (an edge service cannot reach its back end, usually). The health URL decided the step; check the service in the Admin UI. |
| A cycle row reads `notAttempted` | Its block was never started: an earlier block stopped the run (a failed row without `-ContinueOnError`, a row stopped for review, a row needing action), or a child of its own block outlived `-ChildTimeoutMinutes` and no further appliance was shut down in the block. The appliance keeps serving. The detail names the block and the row which stopped the run. Fix the cause, then `-Resume`. |
| `[action needed] <Name>: the child (pid N) still runs; resume when its window has ended` on a resume | The run was interrupted with a child window still open, and the window is still running. Nothing is powered on or off for the row. Wait for the window to end, then `-Resume` again: the row is judged from its transcript and the replacement's power state. |
| `[action needed] <Name>: its child was started on <host>; this machine cannot see whether it still runs; resume on <host> once its window has ended` | The run was interrupted on another machine with a child in flight. A process number means nothing on this machine, so the row is left alone. Resume on the machine named. |
| `[action needed] <Name>: a child may still run (pid unknown: the run was stopped before it recorded the pid); its transcript was written <n> s ago and has no end marker; resume once its window has ended ...` | The run was stopped in the moment between starting the child and writing its process number, so the script cannot ask the process; the child's transcript is still being written, which means the child may still run. Nothing is powered on or off and the launch copy is left for the child. Wait for its window to end, then `-Resume`; after 10 minutes without a write the transcript is judged in any case. |
| `[warn] <vm> (pid N) is still running in its own window`, then `A -Resume of this run on this computer, once the window has ended, judges the row, scrubs the transcript and the package log of passwords and deletes the .cfg and the launch copy.`, then `Without a resume, by hand, once the window has ended:` and one file per line, at the end of a run | The run ended (an error, Ctrl+C, a timed-out window) while a child window was still running. Let the window finish, then `-Resume` on the same computer: the resume does everything the block lists. The list is only for a run nobody resumes: scrub the transcript and the package log of passwords, delete the `.cfg` and the launch copy (it holds the vCenter password). In `Deploy` mode the block reads `A -Resume of this run on this computer deletes the launch copy once the child has ended. It judges no child and scrubs none of these files.`: there the other three files are the administrator's to see to (section 9.7). |
| `[3/3] <Name>: not launched: <sibling>'s child timed out during the shutdown of '<old>'; the old VM is powered on again; -Resume launches it` | A sibling's window outlived `-ChildTimeoutMinutes` while this row's old appliance was being shut down. No further child is launched in the block, so the appliance just shut down is powered on again and serves; `-Resume` shuts it down and deploys once the timed-out window has ended. |
| `<row>: [TimedOut] <vm> still running after <n> min (pid <N>); left running; no further launch in this block` (in a `Deploy` the line ends after `left running`), then in a cycle `[action needed]` and no further `shutdown` heading in the block | A child window outlived `-ChildTimeoutMinutes` (30 in a cycle whose windows take prompts; 120 otherwise): usually a prompt nobody answered. The window is left running and named; the rest of the block is not shut down. Look at the window. In a cycle, when it has ended, `-Resume` judges the row from its transcript and launches the rows left out. In a `Deploy` the row keeps its timeout verdict: once the window has ended, `-Mode Verify -Only <Name>` says how the new appliance stands. |
| `[warn] the folder /tmp/Omnissa is not closed to other users of this computer (<why>). uagdeploy.ps1 writes <name>.cfg there while OVF Tool runs, and this file holds the settings of the new appliance with their passwords in clear. Remove the folder, or run the script on a computer nobody else signs in to` | Since 0.11.22, on macOS and Linux. The folder belongs to another user, or is a link, so the script cannot close it. The deployment goes on. Section 15.1 says what the file holds. |
| `the folder /tmp/Omnissa belongs to the user '<owner>', and '<user>' cannot write into it: ... Nothing was done.` | Since 0.11.22, on macOS and Linux. Omnissa's package uses one folder for every user of a computer, and somebody else deployed from here first. Each deployment of this user would stop at its first step. Have the owner or an administrator of the computer delete the folder, then run again. |
| `[warn] no -SkipCertificateCheck, and [SSLCertAdmin] of the INI names no certificate: ...` | Since 0.11.22. A new appliance comes up with a self-signed certificate on its Admin interface, and without the switch the script refuses it: the row waits for its admin service until `-BootTimeoutMinutes` and stops. Add `-SkipCertificateCheck`, or name a certificate this computer trusts in `[SSLCertAdmin]`. |
| `the export of <Name> names [General] <keys> (<path>): this script leaves these keys empty in an export, ... Nothing is deployed from it: ...` | Since 0.11.22. An export says nothing on where vSphere creates a VM. Such a key in it came from the appliance (an export of an earlier version) or from a person. Export the appliance again with `-SaveBaseline`, and set the key in a column `[General] <key>`. |
| `[warn] the appliance reported [General] <keys>, which no appliance should: these keys say where vSphere creates the replacement. Left empty in the INI. ...` | Since 0.11.22, in an `Export`. Somebody changed the settings of this appliance through its REST API. Find out who before anything is deployed or imported from its export. |
| `-Resume: the run folder is not restricted to the current user, ... -Workbook is not taken back: give it again on this resume, ... Nothing was done.` | Since 0.11.22. Read Step 6: give the parameters named on the command line, or restrict the folder to this user on a local disk. |
| `[warn] the block composition differs from the run's manifest (...); the recomputed blocks run` on a resume | The workbook changed, or `-Only` or `-Environment` narrowed the selection since the run started. The blocks are computed from the rows selected now and named in the detail. Expected after an edit; otherwise check the workbook. |
| `[note] this resume runs the children in this console; the run started in separate windows. Why: <reason>` | The run was started on Windows with `-ThrottleLimit` above 1 and is resumed on macOS or Linux, or the other way round. The blocks and every row's steps are the same; only where the children run differs. Not an error. |
| `[warn] the file turns admin SAML on and its metadata for the admin IdP '<entity>' carries a signing certificate marked CA:TRUE; UAG 26.06 to 26.09.0 drop it (UAG-14582). ...` under the name of its row, in the `File checks` of `Import` | The file to import carries a certificate an appliance of 26.06 to 26.09.0 drops from the admin sign-in. What happens depends on the appliance; the rest of the line says it. With consent the line is a note: the body will carry a re-wrapped copy (section 10.1). |
| `[FAILED] <Name> at step 'admin-saml': admin SAML change: the metadata of the admin IdP '<entity>' in the file carries a signing certificate marked CA:TRUE, which UAG 26.06 to 26.09.0 drop (...) ... Pass -RepairIdpMetadata ... Appliance unchanged.` | The import would change the admin sign-in and leave it broken: the local admin off, the SAML sign-in refused. Nothing was sent. Run again with `-RepairIdpMetadata`, or import a file whose metadata carries a leaf signing certificate (section 10.1). |
| `[warn] <Name>: the admin IdP '<entity>' keeps a signing certificate marked CA:TRUE. The appliance holds the same one, so this import makes nothing worse, ...` | The appliance already holds the certificate, so the import changed nothing about the sign-in. On 26.06 to 26.09.0 the admin SAML sign-in does not work with it: `-RepairIdpMetadata` on the next import sends a re-wrapped copy. |
| `re-wrapped (...): IdP '<entity>': N certificate value(s) re-wrapped as CA:FALSE over the same public key (SPKI SHA-256 ...), valid until <date> (the original until <date>); the copy: <name>-rewrapped.xml. The body carries the copy; the file being imported stays as it is` | Not an error. The import sent the re-wrapped copy, and the copy is kept in the run folder under `import/<Name>/` (section 10.1). |
| `[FAILED] <vm>: the export of <name> has admin SAML on, its metadata for the admin IdP '<entity>' carries a signing certificate marked CA:TRUE, and the INI of its replacement '<vm>' leaves admin SAML off: ... Refused here, before anything is changed ...` | A cycle with `-ImportAfterDeploy -AllowAdminSamlChange`: the import would turn admin SAML on with a certificate the replacement drops. The row stopped before the rename and the shutdown; the old appliance keeps serving. `-Resume` with `-RepairIdpMetadata`, or start a new run with it (section 10.1). |
| `[note] N exported IdP metadata document(s) carry a signing certificate marked CA:TRUE (UAG-14582; <rows>): -RepairIdpMetadata writes a copy re-wrapped as CA:FALSE over the same public key next to each ...` at the end of `Export` | The export is complete. The note says the exported identity-provider metadata would lock the admin sign-in of an appliance of 26.06 to 26.09.0. Run the export with `-RepairIdpMetadata` for a copy to use, or ask for metadata with a leaf signing certificate (section 10.1). |
| `[note] no IdP metadata XML was saved for <rows> (-NoSamlMetadata), so no re-wrapped copy is written ...` | `-NoSamlMetadata` left the metadata files out of the export, so there is nothing to copy. Export without `-NoSamlMetadata` and with `-RepairIdpMetadata`. |
| `[note] the re-wrapped copy is an interim measure for UAG 26.06 to 26.09.0: UAG 26.09.1 and later take the metadata as the identity provider publishes it. Until the upgrade the copy has to be built again whenever the identity provider rotates its signing key ...` | A reminder, printed once per run with a repair. Section 10.1 has the way back to the original metadata. |
| The retirement checklist ends with `7. Security workarounds are not carried over: a new appliance holds what its OVA holds, so a workaround applied from the console of the old appliance is not in <new vm> (for example the script of Omnissa KB 6001933 for CVE-2026-114938, for every release before 26.09.1, whose release notes list the fix). Apply it to <new vm>, one appliance of a load-balanced pair at a time, since such a script can restart the services, then check the appliance again (-Mode Verify).` (in place the line is number 6) | Not an error, and not a finding about this appliance: the script cannot see whether a workaround was ever applied. The line is a reminder, printed with every checklist since 0.10.4. When the old appliance carried a workaround applied from its console, the new VM does not have it: apply it there too (section 12). |
| The same line reads `... is not in <new vm>. For CVE-2026-114938 the OVA of this row is release 26.09.1: the release notes of 26.09.1 say its OpenJDK update addresses the issue, so the script of Omnissa KB 6001933 is for the releases before it. Apply any other workaround the old appliance carried to <new vm>, ...` | The OVA of the row is 26.09.1 or later (0.11.1). For this CVE nothing is left to apply on the new VM, by the release notes. Any other change made on the console of the old appliance is still missing from the new one. |

### 13.7 The end of a run, a resume and the records of the run folder

| What the console says, or what happens | Meaning and action |
|---|---|
| `<Name>: a VM kept outside the folder of its new VM is gone, changed or not readable after the child` in `What failed` | 0.11.7: the step `untouched` failed (section 13.6). `Next:` says what to check in vCenter, and whether a resume is left (`Every row of the run is done, so nothing is left to resume.` once every row is done). |
| `[not launched] <vm>: the child an earlier process started for this row still runs (pid <n>), so nothing is launched for this row in this process; -Resume again once it has ended` (or `may still run (its transcript is still being written)`) on a `Deploy` resume | 0.11.7: the run was stopped while the child of this row ran, and the child still runs (usually in a window of its own). A second child under the name would meet the VM of the first one, so nothing is launched for the row; the other rows go on. With VMs kept in other folders for the row, a `[note]` says they were not read and the folder of a new VM decides nothing for the rest of the run (the `Name free` line of section 13.3). Wait for the child to end, then `-Resume` again. |
| The run ends with a section `What failed` | At least one row is not done. Per row the section names the step, the reason, the one file to open (`Open:`) and what to do (`Next:`), then the command to resume. `summary.txt` in the run folder holds the same text (Step 6). |
| The run ends with a section `Run stopped` and `[stopped] The run was stopped before its end (Ctrl+C in its console). What the run did so far is recorded; the rows not done:` | Ctrl+C stopped the run. The results and `summary.txt` were written first. The rows are listed with what to do; the command to resume follows. A child window still open runs on to its end: resume on this computer once it has closed. |
| `[stopped] The run stopped on an error: <text>. What the run did so far is recorded; the rows not done:` | An error ended the run after its run folder existed (the `ERROR:` line above it has the text). Fix the cause, then resume with the command printed. |
| `<Name>: action needed at deploy`, with `Next: let the child end (one in a window of its own runs on; one in this console ended with the run), then resume on this computer ...` | The run stopped while the child of this row ran. Nothing is to be done by hand but to let the window close. The resume reads the child's transcript and decides: deployed (the verification follows) or failed (in place, the old VM is powered on again). |
| `<Name>: in progress, last step <step> (<result>): the run ended before the row did` | The run was stopped in the middle of this row, between two steps. `Last:` names what the last step recorded, and `Old VM:` says when an old VM is powered off. Resume: the row continues at its first step not done. |
| `<Name>: for review after import` | The import read back with differences. Open the diff the block names. In a cycle, a resume is the go-ahead and continues at the second verification; in `Import` mode the block gives the command which puts the earlier configuration back, ready to copy: `-Mode Import -FromRun '<run folder>' -Only '<Name>' -Apply`. |
| `<Name>: for review after import`, with `Next: check the services of the new appliance first: they did not settle in time. Then resume (the command below): the row goes on at its import, with the settle poll and the read-back; the PUT the appliance accepted is not sent a second time.` | In a cycle, the import was accepted but the edge services did not all report RUNNING within the settle window. Look at the new appliance (Admin UI, or `-Mode Verify`). The resume does not import a second time: it waits for the services again and reads the configuration back. |
| `<Name>: action needed at deploy` in a `Deploy` run, with `Next: let the child end (its window runs on); a resume of a Deploy run does not judge it. Then look at the VM in vCenter. Deployed: check the appliance with -Mode Verify. Not deployed: delete what the child left, then resume (the command below): the row is deployed again, and a VM still under its name stops the resume unless -AllowOverwrite is given.` | A child window of a `Deploy` run outlived `-ChildTimeoutMinutes` and still runs. The script does not read its transcript while the child may still write it, and a `Deploy` resume does not decide for the row. Follow the line: wait for the window, look at the VM in vCenter, then verify or resume. (In a cycle the resume decides by itself, the row above.) |
| `Old VM:  powered off by this run at <time>; the row is back in service only when its replacement is, or when a resume powers the old VM on again` in a block of `What failed` | In place: the old VM of this row is off and its replacement is not in service. The line appears for a row stopped in its middle, for a row needing action, and for a row which failed after its shutdown (at a verification, the import or the step into service). This appliance is out of service until the row is finished or rolled back (section 9.2). |
| `<name>: action needed`, with `Reason: the state file of this row cannot be read, so the script cannot tell where the row stands, and a resume cannot either. Check the appliance and its VMs in vCenter by hand; put the file back from a copy when there is one` | A file under `state/` of the run folder is damaged or is not a state file (a file cut short by a full disk, a file edited by hand). `Open:` names it. The script guesses nothing about this appliance: look at it in the Admin UI and at its VMs in vCenter. `console.log` and `run.log` of the run say how far the row got. |
| `Next: no row is in service, so no replaced appliance is kept for a soak period yet; 'What failed' below says where each row stands, what was put back, and what to do; ...` | The closing line of a cycle in which no row reached the end. No old appliance is to be kept or retired yet; read `What failed`. |
| `Next: the appliances replaced by the <n> row(s) in service are ...; -Resume -Apply continues an unfinished row at its first step not done ('What failed' below has the rows and the command).` | Some rows are in service and some are not. The first half is about the old appliances of the rows in service (keep them for the soak period); the second half is about the others. |
| `Rows: <n> of <m> verified (done), <k> of them still quiesced (out of service).`, then `Next: <k> appliance(s) verified and still quiesced, so out of service: ... To put them into service ...:` and a command | Not an error: the end of a `Deploy` whose appliances boot quiesced and which was not asked to put them into service. Verified means the appliance is what its INI asked for; it is not in the load balancer's pool yet. Copy the command: the resume of the run with `-IntoService` (Step 3). |
| `Put each new appliance into service once it is verified? (yes/no)` before the plan of a `Deploy` | 0.11.2: a selected row boots quiesced and the command line does not say what follows its verification. `yes`: each is un-quiesced after its checks. `no`: each stays quiesced. `-IntoService` or `-StayQuiesced` on the command line answers it ahead. |
| `<Name>: failed at verify`, with `Next: nothing is to be fixed: resume (the command below) and finish the browser sign-in when it opens ...` | Nobody finished the browser sign-in on the new appliance in time. The appliance is deployed and untouched. Resume and sign in; the row is verified, and put into service when the run was asked to. `-SignInAnswerMinutes 0` on the resume removes the time limit of the question which follows a missed sign-in. |
| `<Name>: in progress, last step verify (ok): the run ended before the row did` in a `Deploy` run with `-IntoService` | The run was stopped after the verification of this row and before its way into service. Resume: the row goes on there. |
| `About to CONTINUE the run started <time> (...)`, then `Left for this resume:` | Not an error: the confirmation of a resumed `Deploy` or `Cycle` (Step 6). It counts what is still to do. The phrase to type counts every selected row of the run, the rows already done included, and the line above the prompt says so. |
| `Nothing is left to create, to shut down, to import or to put into service: every row of the run is done.` | The run being resumed is already complete. Typing the phrase changes nothing; any other answer cancels. |
| `[note] the secret (name hidden) named in the manifest of the run being resumed (-SecretName) cannot be read on this computer (<reason>); the credential is asked for instead.` (for the passwords of the new appliances `[note] the root secret (name hidden) named in the manifest of the run being resumed (-RootSecretName) cannot be read on this computer (<reason>); the password is asked for instead.`, or `the admin secret ...` with `-AdminSecretName`) | Not an error (0.11.6). The run read this credential from a vault, the resume took the name of the secret back from the manifest, and this computer cannot read it: no SecretManagement module, a vault locked or not registered here, or a secret of another kind. The question of 0.11.5 follows on the console: answer it, and the resume goes on. To keep the question from coming back, unlock or register the vault (a SecretStore asks for its own password, or is unlocked first with `Unlock-SecretStore`). |
| `the secret (name hidden) named in the manifest of the run being resumed (-SecretName) cannot be read on this computer (<reason>), and nobody can be asked for the credential here (no console, or -NoGuide). Give -SecretName again with a secret this computer can read, or run the resume on a console without -NoGuide, where the credential is asked for (a script passes -Credential).` (for the passwords of the new appliances `the root secret ...` or `the admin secret ...`, with `-RootSecretName` or `-AdminSecretName`, `the password`, and `-RootPassword` or `-AdminPassword` for a script) | 0.11.6: the same secret could not be read, and this resume has nobody to ask: no console, or `-NoGuide`. Nothing was done. Unlock or register the vault and resume again, or give the vault parameter with a secret this computer can read, or resume on a console, where the question follows. A script may pass the credential or the password itself. A secret is read only where a row still needs it (Step 6, "A run which read its passwords from a vault"). |
| `[note] the admin password of the new appliances could not be read from the vault secret (name hidden) of the run: <reason>` | 0.11.6: a new appliance answered with its local admin, the run held no admin password yet, and the vault secret its run named could not be read. The question of 0.10.4 follows on a console (`admin password of the NEW appliances, as set at their deployment`). With no console, or with `-NoGuide`, the row fails and names the secret: `the admin password of the new appliances is needed to sign in to <target>, and the vault secret (name hidden) the run named (-AdminSecretName) cannot be read on this computer. Run -Resume on a console without -NoGuide (the password is asked for there), or give -AdminSecretName with a secret this computer can read (a script passes -AdminPassword)`. |
| `[<pos>/<n>] <Name>: the child (pid <n>) of an interrupted run has ended; judging its transcript`, then `[OvfDeployed] <vm> (judged from the transcript after an interrupted run)` | Not an error. The resume found the child of a stopped run ended, read its transcript, and found the success line with the replacement powered on. Nothing is uploaded a second time; the verification follows. Under `-NoVCenterCheck` the transcript alone decides, and the detail of the deploy step says `the replacement is not checked (-NoVCenterCheck)` (since 0.11.6; before, a vCenter credential in the resume made it log in to vCenter all the same). |
| A column `Process` in the results table, with `earlier` on some lines, and `Steps of earlier processes of this run: <n>` | Not an error. After a resume the table lists every step of the whole run; `earlier` marks the steps an earlier process of the run ran. The note under the table says the same. |
| An empty `DurationSec` in `results.csv` | The step was run by an earlier process which was killed before it could write its results (a closed window, a power cut). The step itself is on record with its result and its time; only its duration is not known. Empty never means zero. |
| A step reads `superseded` in `results.csv` | In place, the step was done for an earlier replacement of the row, which was then found off or gone; the row was deployed again, and the step ran again for the new VM (section 9.2). Nothing to do. |
| `[warn] <what> could not be written (<reason>); the run's own result stands` (`<what>`: `the results of the run`, `summary.txt`, `results.csv and results.json`) | A record of the run could not be written: a full disk, a permission, a file held open by another program. The run itself, its exit code and the state files are not affected. The two results files do not depend on each other: `results.json` is written although `results.csv` is held open by a spreadsheet, and the other way round. Free the cause; a `-Resume` writes the records again, also when nothing is left to do. |
| `[warn] the console log <path> cannot be written (<reason>); the run goes on without it` | Another program held `console.log` (a viewer which locks the file, a scanner) for three attempts in a row, or the disk is full. The console log stops here; everything else goes on. Follow the file with a viewer which does not lock it. |
| `[warn] the error log <path> cannot be written (<reason>); the run goes on without it` | The same for `errors.log`. An error log named with `-ErrorLog` is different: when it cannot be written, the run stops, as before. |
| `Console log: not kept (-NoConsoleLog, or it could not be written)` under `Run folder:` | `-NoConsoleLog` was given (or came back from the manifest on a resume), or the warning above was printed earlier. |
| No `summary.txt`, no `console.log` and no `errors.log` after a run | The run was a dry run: a dry run has no run folder. Or, for `summary.txt` alone: the process was killed outright; the next `-Resume` writes it. |
| `(not logged: the answer has a colon before an @, as a password inside an address has)` in `console.log`, in the place of a typed answer | Intended. The answer had the shape of a password inside an address (`user:password@host`), so it was kept out of the file. Nothing else changed: the run took the answer as typed, or refused it as the vCenter question does. |
| The lines of a child in its own window are missing from `console.log` | By design: `console.log` holds what the main console showed. The child's record is its transcript, `deploy/<Name>/<vm>.transcript.txt`. |

## 14. Parameter reference

The list below is the PARAMETERS page of `-Help`, taken from the script when this guide is built.

<!-- parameters:begin -->
| Parameter | Meaning |
|---|---|
| `-Mode <name>` | Export, Verify, Import, Deploy or Cycle. Required unless -Resume names a run; asked for from a list on a console. |
| `-Workbook <path>` | The workbook (.xlsx, sheet UAGs; needs the ImportExcel module) or a .csv with the same columns, saved as CSV UTF-8. Asked for on a console when omitted (? opens a Browse window). |
| `-WorksheetName <n>` | Sheet to read. Default: UAGs. Recorded in the manifest: -Resume reads the same sheet and refuses another one (letter case aside). |
| `-OutputRoot <folder>` | Root of the runs folder. Default: ~/UAG-Automation. Recorded in the manifest when given (on the command line or in the settings file): a -Resume of Deploy or Cycle looks for the earlier exports of a row with no baseline under the same folder. |
| `-Only <names>` | Only rows whose Name, Fqdn, IniFile or IniFile name without its extension is listed. Applied before the Enabled column. On -Resume a name must be a row of the run. |
| `-Pick` | Every mode: after the workbook, -Environment and the Enabled column select the rows, a picker lists them and exactly the rows marked run (a new run records their Names as -Only, read back by Name alone on -Resume). The picker is the terminal grid of the module Microsoft.PowerShell.ConsoleGuiTools when it is installed (the script never installs it: Install-Module Microsoft.PowerShell.ConsoleGuiTools -Scope CurrentUser), else a numbered list taking 1,3-5 or all. Nothing picked ends the run with exit code 2. On -Resume the picker lists the rows of the run only. Needs a console; not with -Only or -NoGuide. The guided walk asks no rows question with -Pick. |
| `-Environment <names>` | Only rows whose Environment is listed, without regard to letter case; a blank Environment cell reads Default, so -Environment Default selects it. |
| `-Resume <run folder>` | Continue an earlier run: its mode, workbook and recorded parameters come from manifest.json unless given again (one note lists them), the sheet, the output folder of Deploy and Cycle and the names of the vault secrets among them; appliances already done are skipped after a live re-check. Never taken back: -Apply, -Force and -NoGuide (a resume on a console may answer the questions its run had nobody for, and each run is confirmed on its own), the passwords and the credentials. Only the rows of the run continue: a selected row the run never had is left out with a note. See RUN FOLDER for what a resume refuses. |
| `-Credential <cred>` | The UAG local admin credential (unattended runs). Otherwise one prompt per run; a cycle asks only when a row with AuthMode JWT or Basic still has a step on its old appliance. |
| `-SecretName <name>` | A PSCredential from a SecretManagement vault. Recorded in the manifest by its name once the secret was read, never the secret: -Resume reads the same secret where a row still needs it, from a run folder restricted to the current user, unless -Credential is given; a secret this computer cannot read is asked for on a console instead (RUN FOLDER). The name prints as (name hidden) unless -ShowSecretNames. |
| `-ShowSecretNames` | Every mode: print the names of the vault secrets (-SecretName, -RootSecretName, -AdminSecretName and each entry of -AdminUserSecretName, from the command line, the settings file or the manifest of a resume) where a line names one: in single quotes in a sentence, as the argument itself on a command line. A name prints only once the vault has read its secret in this run: a name the vault could not read, or has not read yet, stays (name hidden), in the text of the vault too, since it may be a password typed into the wrong parameter. By default since 0.11.9 every console line, note, warning, error and record of the run shows (name hidden) in place of such a name, and a text of the vault quoting the name (The secret \<name> was not found.) is rewritten the same way; an error says which secret failed by its parameter (-RootSecretName: The secret (name hidden) was not found.); manifest.json alone keeps the names, for -Resume. The user names of -AdminUserSecretName stay visible. A value of a secret, a passcode or a password is never printed, with or without the switch. Recorded in the manifest: -Resume takes it back only from a run folder restricted to the current user (RUN FOLDER), else one note. Not a key of the settings file. |
| `-Browser <name>` | AuthMode SAML: the browser for the sign-ins, by name (Chrome, Edge, Firefox, Chromium, Brave, Vivaldi, Opera, Arc, Safari) or as the path of its program. Default: the first found. Windows: Chrome, Edge, Firefox. macOS: Chrome, Edge, Firefox, Chromium, then Safari. Linux: Chrome, Edge, Chromium, Brave, Vivaldi, Opera, Firefox. Chrome, Edge and the Chromium family are driven through their debug port; Firefox needs geckodriver. |
| `-SharedBrowserProfile` | AuthMode SAML: one browser for every sign-in of the run, on a temporary profile made for the run and deleted at its end; the later sign-ins open as tabs and ride the session at the identity provider. Opt-in since 0.10.5: the local port the browser is steered through stays open for the whole run, so on a computer several people sign in to, leave it off. |
| `-BrowserProfileDir <folder>` | AuthMode SAML: one browser for every sign-in of the run (as -SharedBrowserProfile), on a folder kept for the sign-in browser of this script, used by this run and by later runs and never deleted. A new folder, an empty one, or one an earlier run of this script made; never the profile folder of an installed browser. At the end the cookies of the appliances are deleted from it; what the identity provider keeps stays on the disk, so keep the folder private. |
| `-FreshBrowserProfile` | AuthMode SAML: a new, empty browser profile for every sign-in, closed and deleted right after it. The default since 0.10.5; the switch names it and excludes the two above. |
| `-NoBell` | No bell of the console when a browser window opens for a sign-in or a question waits for it. |
| `-SignInAnswerMinutes <n>` | AuthMode SAML: how long the question after a sign-in nobody finished waits for its first key before the row fails. Default 10; 0 waits with no limit. The time limits of the identity provider itself are not changed by it. |
| `-SkipCertificateCheck` | Accept an untrusted admin certificate of an appliance (lab use, and a fresh appliance). The credential can reach an impostor. The vCenter calls follow -VerifyVCenterCertificate. |
| `-ThrottleLimit <n>` | Export and Verify: appliances at a time in runspaces, 1-16, default 4 (1 runs in this process). Deploy on Windows: uagdeploy children at a time in separate windows. Cycle on Windows: the same per block, only when given above 1; not given, every child runs in this console. |
| `-TimeoutSec <n>` | Per request. Default 120. |
| `-NoIni` | Export: leave out the record of the appliance's own Admin UI INI (\<Name>.adminui-export.ini, read through ?format=INI). The JSON, the deployable INI and its side files are written all the same, and a failed read of the record cannot fail the row. Not with -SaveBaseline. |
| `-Redact` | Export: replace the value of every known secret key, inside nested objects too, with [REDACTED] in the JSON, the INI and its side files, and hide the user name and password of every URL; such files cannot be imported. |
| `-AdminUIINI` | Export: write the byte-exact Admin UI form of the deployable INI instead of the deployable one (file pointers left empty, 2606+ quoting), for comparing against the appliance's own export. |
| `-NoCertificates` | Export: skip the interface chains and the certificate inventory PEMs. |
| `-NoSamlMetadata` | Export: skip the SAML metadata documents. |
| `-SamlSpHostName <h>` | Export: also save the SP metadata the appliance generates for this external host name (one per SAML edge service, one for admin SAML). |
| `-IniFolder <folder>` | Verify, Deploy and Cycle: where a relative IniFile of the workbook resolves. Default: the workbook's folder. |
| `-ExpectRelease <YY.MM[.P]>` | Verify, Deploy and Cycle: the release every selected appliance must report, in place of the release of the OVA its INI names (26.09, or 26.09.1 to require the patch level too). It serves an INI still naming the OVA of another release, an OVA whose file name holds no release, and a Verify row with no INI or with an INI naming no OVA. |
| `-VerifyPollSeconds <n>` | Verify, Deploy and Cycle: seconds between the two stats reads, 1-120. Default 10. |
| `-ServiceWaitMinutes <n>` | Verify, Deploy and Cycle: how long check 4 waits for two reads in a row, -VerifyPollSeconds apart, with every expected edge service RUNNING, 0-60. Default 10. After a first boot the stats lag the services by a minute or more; a service re-registering after an import drops out of the stats for a while. |
| `-VCenterCredential <cred>` | Verify, Deploy and Cycle: the vCenter credential for check 1 (Verify: the INI's target), the placement discovery, the VM-name lookup, the rename and the launch copy (Deploy and Cycle). Deploy and Cycle prompt once without it. With -NoVCenterCheck, Verify ignores it, and Deploy and Cycle use it only for the launch copies of the children still to run (a resume with no child left needs none). A run naming two or more vCenter servers never sends it to all of them unasked (VCENTER above). |
| `-VCenterCredentialByHost <hashtable>` | Verify, Deploy and Cycle: the credential of each vCenter Server, @{ '\<host>' = \<cred> }. A key is a host (every port) or host:port, without regard to letter case; a value is a credential, and the same one may be given for several. A server not named takes -VCenterCredential. Needed with no console when a run names two or more vCenter servers (Verify applies the rule only when -VCenterCredential is given: it never asks for a credential). Never recorded: give it again on -Resume. |
| `-NoVCenterCheck` | Verify, Deploy and Cycle: no vCenter lookup, no check 1, no placement discovery. Deploy then replaces a same-named VM without a question (uagdeploy's \-\-overwrite). Not with -InPlace. |
| `-VerifyVCenterCertificate` | Verify, Deploy and Cycle: trusted certificates only for the script's vCenter calls and for OVF Tool (no -noSSLVerify). Default: the vCenter certificate is not verified (VCENTER above). |
| `-BaselineFolder <folder>` | Deploy and Cycle: where the baselines are read, the export a row with a blank IniFile deploys from. Export with -SaveBaseline: where they are written. Default: a folder named baseline next to the workbook. |
| `-SaveBaseline` | Export: the export of each row exported becomes its baseline (the one before is kept once as \<Name>.previous). When a part of the export could not be read, the baseline stays as it was and the part is named. Not with -NoIni, -Redact or -AdminUIINI. |
| `-OvaPath <file or URL>` | Deploy and Cycle: the OVA for [General] source of every selected row, a file or an http(s) URL; the plan names each row whose own source it replaces. |
| `-VCenter <host[:port]>` | Deploy and Cycle: the vCenter of the placement discovery for an INI with no target. The host alone: a value with a user name or a password is refused (the credential is -VCenterCredential). |
| `-DatacenterFolder <path>` | Deploy and Cycle: the vCenter folder above the datacenter of a built target (Prod/Site A). Not given: asked once per datacenter on a console, the top level otherwise. |
| `-NoPlacementDiscovery` | Deploy and Cycle: no placement read from vCenter, so no target, ds, VM folder or network key is filled: a missing target or ds is an error, a missing network key stays as the INI has it (Cycle -InPlace: an error). The source is no part of the placement: -OvaPath still sets it, and a row without one is asked for the OVA on a console; with no console, or with -NoGuide, a missing source is an error. |
| `-IntelligenceCredentials <hashtable>` | Deploy and Cycle: the Workspace ONE Intelligence credentials file per settings name, for unattended runs: @{ '\<name>' = '\<file>' }. |
| `-NoIntelligence` | Deploy and Cycle: leave Workspace ONE Intelligence off when a credentials file is missing (its sections are left out of the prepared INI). |
| `-UagDeployScript <path>` | Deploy and Cycle: Omnissa's uagdeploy.ps1; uagdeploy.psm1 must sit next to it. Asked for on a console when missing. |
| `-PackageRelease <YY.MM>` | Deploy and Cycle: the release of the deployment package; an older OVA is refused, a newer one warned about. |
| `-RootPassword, -AdminPassword <SecureString>` | Deploy and Cycle: the appliance passwords for every selected INI. Prompted twice when missing. |
| `-RootSecretName, -AdminSecretName <name>` | Deploy and Cycle: the same from a SecretManagement vault (SecureString or PSCredential). Recorded in the manifest by their names, never the secrets: -Resume reads the same secrets where its rows still need them, from a run folder restricted to the current user; a secret this computer cannot read is asked for on a console instead (RUN FOLDER). The names print as (name hidden) unless -ShowSecretNames. |
| `-AdminUserSecretName <hashtable>` | Deploy and Cycle: the vault secret (SecretManagement, a SecureString or a PSCredential) holding the password of each Admin UI user an INI adds in an [AdminUser] or [AdminUserN] section, @{ '\<user>' = '\<secret name>' }. A user not named is asked for once on a console, typed twice; with no console, or with -NoGuide, the dry run stops on it. One password per user name for the whole run, only while a child is still to run for a row naming the user. The module's policy applies, and a password holding a semicolon or a colon is refused: the module splits on them. The passwords reach each child through an environment variable and the stock -newAdminUserPwd, never a file, a log or a command line. Recorded in the manifest by the names of the secrets read, never the secrets (a name whose secret was not read is not recorded): -Resume reads the same secrets, from a run folder restricted to the current user. Each name prints as (name hidden) unless -ShowSecretNames; the user names stay visible. |
| `-UemPassword <hashtable>` | Deploy and Cycle: the UEM console password per section kind, SecureString values: @{ Airwatch = \.\.\.; AirwatchTunnelGateway = \.\.\.; AirwatchContentGateway = \.\.\.; AirwatchSecureEmailGateway = \.\.\. }. |
| `-OvfToolPath <path>` | Deploy and Cycle: OVF Tool for -VerifyOva. Default per OS; the package itself looks in its own two places only. |
| `-VerifyOva` | Deploy and Cycle: ovftool \-\-verifyOnly on each OVA before anything starts (runs OVF Tool locally). |
| `-AllowOverwrite` | Deploy and Cycle: replace a VM of the same name in the VM folder the new VM goes to (warning instead of error; since 0.11.7 a VM of the name in another folder needs no switch: OVF Tool leaves it alone, read from the stock script and the OVF Tool options, not yet proven in the lab). Read section 9.2 of the guide first: a new name is the rule, since OVF Tool powers the VM off and deletes it. A cycle never replaces the old VM of another row with it, and the vCenter lookup of a cycle lets it replace only a VM which is powered off: side by side never the old VM of the row; in place also the old VM of the row itself (a replacement under its name) and the VM an earlier attempt of the row left. In place the guard before each launch applies the same rule, and the shutdown step asks it first, so no appliance is shut down for a launch the guard would stop. Not with -RenameOld. |
| `-AllowAddressInUse` | Deploy and Cycle: an INI address answering ICMP, 443 or 9443 is a warning instead of an error. |
| `-AllowPasswordInTarget` | Deploy and Cycle: a vCenter password inside target= is accepted with a warning. |
| `-NoAddressProbe` | Deploy and Cycle: no ICMP or TCP probe of the INI addresses. Cycle -InPlace: also no probe after the old VM is off, the check which finds another host still answering on an address of the row and then powers the old VM on again; with the switch the new appliance is deployed onto its addresses whatever answers there. |
| `-OvfToolPrompts` | Deploy and Cycle: no launch copy; ovftool asks for the vCenter password in this console (serial runs only, and an apply needs a console). |
| `-ChildTimeoutMinutes <n>` | Deploy and Cycle, separate windows only: a child still running after this long is left running and named, 5-600. Default 120; in a cycle whose windows take prompts (-AllowChildPrompts) 30 is in effect when the parameter is not given. Cycle: a timed-out child stops further launches in its block. |
| `-AllowChildPrompts` | Deploy and Cycle on Windows with -ThrottleLimit above 1: the module's own prompts (SNMP, PFX, RADIUS, OIDC, outbound proxy) are answered in each child's window instead of keeping the children in this console; with -InPlace an appliance is off while its window waits. |
| `-TailOrder <Seq`\|`Finish>` | Cycle: the order of the chains after the children of a block. Seq (default): the row order of the block; the chain of the second row waits for the first row's child even when its own child finished first. Finish: the order the children finish. |
| `-BootTimeoutMinutes <n>` | Deploy and Cycle: how long to wait for the new appliance's admin API before the verification fails, 1-120. Default 20. In place it also bounds the wait for the old appliance's admin API after a restore, before the quiesce of -DrainSeconds is taken back. |
| `-ImportAfterDeploy` | Cycle: import the export of the old appliance into the new one before the second verification (uagName and quiesceMode set for the new one; the admin SAML guard applies). |
| `-ManualCutover` | Cycle: no quiesce change on either appliance; the operator moves the pool by hand after the second verification. |
| `-IntoService` | Deploy: after its verification each appliance is put into service: un-quiesced, 200 on its health URL within -CutoverWaitSeconds, the seven checks once more. Kept with the run; also given on a -Resume to finish a run which ended verified and quiesced. |
| `-StayQuiesced` | Deploy: leave the appliances quiesced after their verification, with no question. An appliance whose INI sets no quiesceMode=true is in service from its first boot all the same. Not with -IntoService. |
| `-InService` | Verify: expect every appliance in service (quiesceMode false, 200 on its health URL), whatever its INI says. Recorded in the manifest: a -Resume with the other value is refused, as is another -ExpectRelease. |
| `-RetireOld` | Cycle: print the retirement checklist for the old appliance after the cut-over (or the in-place finish). This script never deletes a VM. |
| `-CutoverWaitSeconds <n>` | Cycle, and Deploy with -IntoService or a yes at its one question: the window of each wait after a quiesce change (the overall status, then the health URL), 30-900. Default 300, the five minutes a 2609 appliance can take. Deploy with -StayQuiesced ignores it, and so does a Deploy with neither switch when its one question is not asked (no console, -NoGuide, or no row booting quiesced). |
| `-InPlace` | Cycle: replace on the same addresses: shut the old appliance down through vCenter after its export, deploy on its addresses, finish by putting the new one into service (IN PLACE above). Needs the vCenter API; the old VM keeps a different name (or is renamed, -RenameOld) and stays powered off. |
| `-ShutdownWaitSeconds <n>` | Cycle with -InPlace: how long the guest shutdown may take before the question of the hard power-off (or the hard stop of -ForcePowerOff), 30-900. Default 180. |
| `-ForcePowerOff` | Cycle with -InPlace: a hard power-off without a question when the guest shutdown is refused or not done within -ShutdownWaitSeconds (the behavior of 0.8 and 0.9). |
| `-RenameOld` | Cycle with -InPlace: rename each old VM to \<its name>\<suffix> after its export, before its shutdown; the new VM may then take the old name. Not with -AllowOverwrite. |
| `-OldVmSuffix <text>` | With -RenameOld: the text added to the old VM's name. Default -old. |
| `-DrainSeconds <n>` | Cycle with -InPlace: quiesce the old appliance, wait for its 503, then this long, before the shutdown, 0-3600. Default 0 (no quiesce; the shutdown at once). |
| `-FromRun <run folder>` | Import: an earlier run of this script; the source of each appliance is its export (or its pre-change backup). |
| `-JsonFolder <folder>` | Import: a folder holding one \<Name>.json per row (the aggregate, as an export writes it). One of -FromRun and -JsonFolder. |
| `-TestConnection` | Import, dry run only: GET each appliance, check the answer and preview the identity match. Needs the credential. |
| `-ContinueOnError` | Import: the next appliance after a failure. Cycle: the next block after a block with a failed row (never after a review stop or an action-needed row); the import inside a cycle row is unchanged. |
| `-AllowNewest` | Import with -JsonFolder: when the recursive search finds more than one \<Name>.json, take the newest instead of stopping. Recorded in the manifest: -Resume takes the newest too. |
| `-ClearQuiesceMode` | Import: set systemSettings.quiesceMode to false in the body before the PUT. Without it a file exported from a quiesced appliance quiesces the target (a warning is printed either way). |
| `-AllowAdminSamlChange` | Import, and Cycle with -ImportAfterDeploy: allow a file which turns admin SAML on, turns it off on an appliance which has it on, points it at another IdP or carries different metadata for the admin IdP. Read IMPORT first. |
| `-RepairIdpMetadata` | Export, Import, Deploy and Cycle: re-wrap an IdP signing certificate marked CA:TRUE as CA:FALSE over the same public key (UAG-14582: UAG 26.06 to 26.09.0 drop it from the admin SAML provider; 26.09.1 takes it), in a copy kept in the run folder; the new certificate is valid for ten years and is signed by a key made in memory and discarded. The INI, the metadata file and the exported files are never written. Without it a console is asked once per run; with nobody to ask, Deploy, Cycle and Import refuse the row where the lockout would follow, and Export writes no copy. Read IMPORT and DEPLOY first. |
| `-AllowCrossAppliance` | Import: allow a file whose uagName, ip0 or ip1 differ from the appliance (disaster recovery), or which has none of the three to compare. Read IDENTITY MATCH AND DISASTER RECOVERY first. |
| `-NoSideObjects` | Import, and Cycle with -ImportAfterDeploy: the aggregate only; no ssh keys through /v1/config/system, no auth-method objects. |
| `-SettleTimeoutMinutes` | Import, and Cycle with -ImportAfterDeploy: how long to wait for every edge service to report RUNNING after the PUT, 0-60. Default 10; 0 turns the poll off. |
| `-SettleStableCount` | Import, and Cycle with -ImportAfterDeploy: RUNNING polls in a row before the appliance counts as settled, 1-10. Default 2. |
| `-SettlePollSeconds` | Import, and Cycle with -ImportAfterDeploy: seconds between stats polls, 5-120. Default 10. |
| `-Apply` | Import, Deploy and Cycle: do it. Without it nothing is sent and nothing is created (a dry run). |
| `-Force` | Import, Deploy and Cycle with -Apply: skip the confirmation phrase (unattended runs). |
| `-AuditLog <path>` | Append-only audit log (file or folder; a folder gets uag-automated-deploy-audit.log). Recorded in the manifest when given (on the command line or in the settings file): -Resume writes to the same log. |
| `-ErrorLog <path>` | Error log (file or folder; a folder gets uag-automated-deploy-errors.log). Default since 0.10.3: errors.log in the run folder, from the moment the run folder exists; a dry run writes none unless this parameter is given. Recorded in the manifest when given (on the command line or in the settings file): -Resume writes to the same log. |
| `-NoConsoleLog` | Keep no console.log in the run folder. By default every line the console shows is kept there, colors removed and secrets masked (LOGGING below). Recorded in the manifest: -Resume keeps none either. |
| `-SettingsFile <path>` | A JSON file of defaults (SETTINGS FILE above) in place of uad-settings.json next to the script. A file not found is an error. Recorded in the manifest by its path: -Resume reads the file again, only from a run folder restricted to the current user (else one note, and the file next to the script). |
| `-NoSettingsFile` | Read no settings file, not even uad-settings.json next to the script. Not with -SettingsFile. |
| `-Guide` | Start the full walk of questions even with parameters given; a parameter given is not asked for again (GUIDED INPUT above). |
| `-NoGuide` | Never ask a guided question; a missing value is an error naming its parameter. |
| `-NoColor` | Plain console output, no colors. The script does not read NO_COLOR; OMNISSA_UI_COLOR=0 is the same as the switch, OMNISSA_UI_COLOR=1 forces the colors on even when the output is redirected. |
| `-Help` | This help. |

<!-- parameters:end -->

## 15. Security in plain words

The short version: this script carries the master keys of the gateway estate, so it is run like a
locksmith carries keys. From one trusted place, on a quiet path, with nothing left lying around.
`SECURITY.md` in the package is the full page; this section explains each point in plain words.

### 15.1 What the script holds, and for how long

During a run the script holds the vCenter password, the UAG root and admin passwords, the UEM console
password and, for SAML rows, the browser session of each appliance. Think of them as keys in a pocket:
they are asked for once, used, and gone when the run ends. Every log, report, state file and console
line shows `********` in their place; the console log of the run folder (section 15.5) records a
password prompt as the word `(hidden)`. Two files hold passwords in clear while a deployment runs:
the launch copy and the settings file of Omnissa's package, both below.

A password read from a SecretManagement vault (`-SecretName`, `-RootSecretName`, `-AdminSecretName`)
stays in the vault. Since 0.11.6 the manifest of the run names the vault secrets the run read, so
a resume reads the same ones: the name of a secret, like a user name, is in the run folder; the
secret itself never is. The name of the local admin secret is written there only once the secret
was read, so a text the vault could not read as a name (a password typed into `-SecretName` by
mistake) never stays in the run folder. Since 0.11.9 no name of a vault secret is printed at all
unless `-ShowSecretNames` is given: every line and every record of the run (the console,
`console.log`, `run.log`, `errors.log`, `summary.txt`, the results, the audit log, the command line
of a guided run) shows `(name hidden)` in its place, the text of the vault quoting a name included,
and `manifest.json` alone keeps the names, for a resume. The switch prints names, never a secret,
and only a name the vault has read in the run: a name it could not read stays hidden, since it may
be a password typed into the wrong parameter. A resume takes the switch back only from a run
folder restricted to the current user.

A name in a manifest is also an instruction to the next resume: "read this secret". Whoever could
write into the run folder could put the name of another secret of the same vault there, and an
unattended resume would read it. So a resume takes the names back only from a run folder
restricted to the current user at the moment of the resume, which the script checks on the
folder itself (Step 6, "Only from a run folder kept private"). From a run folder on a share,
given as a link, or open to another account, the names stay where they are, one note names the
parameters to give again, and the resume asks as it would with no vault. Keep the output folder
on a local disk, private to the account which runs the script.

Omnissa's `uagdeploy.ps1` receives the passwords in two ways only: environment variables of its own
process, and a temporary copy of the INI, the launch copy. The launch copy is the one file this
script writes which holds a password: the vCenter password, inside its `target=`, while the child
runs. Plainly:

- It sits in the row's folder, `deploy/<Name>/<vm>.launch.ini`, restricted to the current user. When
  the run folder cannot be restricted (a network share), it goes into a private folder under the
  temporary folder instead, or the child is not started at all.
- It is deleted the moment its child ends.
- After an interrupted run (a crash, a closed window), a copy can be left behind. `-Resume` of the run
  deletes it once its child has ended. Without a resume, the administrator deletes every
  `*.launch.ini` under the run folder (and any `uag-launchcopy-*` folder under the temporary folder)
  by hand.
- `-OvfToolPrompts` avoids the copy: OVF Tool then asks for the vCenter password in the console
  (serial runs only).

**The other file: `<name>.cfg`.** Omnissa's package writes a file of its own for OVF Tool: the whole
settings document of the new appliance, in clear. It holds the UEM console password, the RADIUS
shared secrets, the passwords of extra Admin UI users, and the private keys of the PEM files the INI
names. This script does not change the package; it cleans up after it.

- **Where it is.** On macOS and Linux: `/tmp/Omnissa/<name>.cfg`. On Windows: the `Omnissa` folder
  of the user's roaming application data (`%APPDATA%\Omnissa`).
- **Who can read it.** On Windows the folder belongs to the user. On macOS and Linux the package
  would make a folder in `/tmp` which every account of the computer can read. So since 0.11.22 the
  script makes `/tmp/Omnissa` before each child, with rights for the current user alone, and closes
  a folder of the user's own which others could read. A folder with another owner, or a link, it
  cannot close: a warning says so and the deployment goes on. Have the folder removed first, or
  deploy from a computer nobody else signs in to. A folder of another user this user cannot write
  into stops the run before anything is done.
- **When it goes.** The script deletes it after each child, and since 0.11.22 also when Ctrl+C or an
  error ends the run together with its child. After a process killed outright, or a
  child left running, it stays: the `-Resume` of a `Cycle` deletes it once the child has ended;
  after a `Deploy` the administrator deletes it by hand.

### 15.2 Where a password can be seen

Omnissa's script hands the root and admin passwords, and the vCenter password, to OVF Tool on OVF
Tool's command line. This is how Omnissa's package works, and this tool does not change Omnissa's
package. While OVF Tool runs, another person signed in to the same machine could see them in the list
of running processes. The other passwords of the settings sit in the file `<name>.cfg` meanwhile
(section 15.1). So the deployment runs from a machine nobody else is using at the time: a
dedicated administration machine or a jump host.

The same holds for the browser of the SAML sign-ins. The script steers it through a port on the
machine itself (`127.0.0.1`), and another program of another user on the same machine could talk
to this port. By default the port is open only while a sign-in is in progress. With
`-SharedBrowserProfile` or `-BrowserProfileDir` the browser, and with it the port, stays open for
the whole run; section 15.9 says what this means and why the two switches are for a machine
nobody else is signed in to.

### 15.3 The vCenter certificate: who is on the other end?

A certificate is how a computer proves "I really am vCenter". By default the script and OVF Tool do not
check it (section 7.1), because most vCenter Servers present a certificate the deploying machine does
not trust, and the run would stop. The risk: a machine pretending to be vCenter could collect the
vCenter password. On a trusted management network the risk is small; in production the safe choice is
to install the root certificate of vCenter's certificate authority on the deploying machine and add
`-VerifyVCenterCertificate`.

**A wrong host in an INI.** The script learns which vCenter to talk to from the `target=` line of
each INI. A typing error there, or a line somebody changed, would point the run at another machine.
With one vCenter in the run, the host line printed before the login is the administrator's check.
With several, the script goes further since 0.10.2: no vCenter receives a credential until the
administrator said yes for this very host, at a question or through `-VCenterCredentialByHost`
(section 7.4). A run with no console stops instead of guessing.

### 15.4 Keep the admin door on the inside

Every appliance has an admin interface on port 9443. The script needs it, and so does an attacker.
Port 9443 belongs on the management network only, never on the Internet. The script reaches it from
the administration machine; nothing else needs to.

### 15.5 The INI files and the run folder

- An INI file is a plain text file. A password written into it sits there for anyone who can open the
  file. The dry run warns about such a value (without showing it) and the script never copies it into
  a prepared INI. The fix: take the value out of the INI, let the script ask for it (or pass it with
  `-UemPassword` or from a vault), and change the password if the file was ever shared.
- Asterisks are not a password. A line such as `apiServerPassword=*****` comes from an export: the
  appliance printed stars in place of its secret. Since 0.10.7 the dry run says nothing about such a
  line and copies it. A real password in a line the deployment package never reads is left empty in
  the prepared INI, so the copy in the run folder holds no secret either way (section 11.1).
- The baseline folder (section 4.5) holds an export of each appliance too, and is meant to be shared
  by the administrators of the fleet, so it is not restricted to one user as a run folder is. It
  holds no password and no private key. Give the folder the protection of the workbook, and keep it
  off any place outsiders can read.
- The run folder holds the exports: the whole configuration of each appliance, with host names,
  addresses, back-end URLs and certificates: a map of the estate. The appliance masks its passwords in
  it (`SECURITY.md`, "Known limits", says what may still stand there), and a launch copy holds one
  while a child runs (section 15.1). `results.csv` is safe to open in a spreadsheet: since 0.11.22 a
  cell which reads as a formula has an apostrophe in front. Access to the output
  folder and to the INI folder stays limited to the administrators, and old run folders are deleted
  when the organization's retention rules say so.
- **A run folder is also input to its resume, so keep it on a local disk of the computer which runs
  the script.** The manifest says which programs, places and vault names come back, the state files
  where each row stands, and a prepared INI what is deployed. A file changed there by another hand
  changes what a resume does: whoever can write the folder decides what the resume deploys and
  where its credentials go. So the script restricts each run folder to the current user, which it
  cannot do on a share. From a folder still restricted, a resume takes the vault names (since
  0.11.6) and the programs and places (the workbook, `-FromRun`, `-JsonFolder`, `-UagDeployScript`,
  `-OvfToolPath`, `-Browser` as a path, `-BrowserProfileDir`, `-VCenter`, `-SkipCertificateCheck`,
  `-AuditLog`, `-ErrorLog`; since 0.11.22) back by itself. From any other it shows them on the
  console and asks once, or, with nobody to ask, wants them given again (Step 6). The state files, the prepared INIs, the OVA and the INI folder are read as they stand.
  Never resume a run folder received from somebody else.
- Since 0.10.3 the run folder also holds three records of the run itself. Think of them as the
  notebook of the run: useful to read, and not to be left on a desk.
  - `console.log` is a copy of what the console showed. So it holds what the console holds: host
    names, addresses, VM names, user names, paths, and the answers typed at plain questions (a
    path, a name, `yes`, the confirmation phrase). A password is never in it. Where the console
    asked for a password, the file says `(hidden)`: not the password, and not a row of asterisks
    either, which would give its length away. Every other secret the run knows reads `********`,
    as on the console.
  - `errors.log` holds every failure and warning, with the same masking.
  - `summary.txt` holds the run on one page, with the parameters of the run. No password and no
    credential is among them; a credential appears by its user name only.
  - What is not in `console.log`: the output of a child running in a window of its own (its
    transcript under `deploy/<Name>/` is the record, and the script scrubs it of passwords once
    the child has ended), and the error output of a child in this console.
  - When a child fails, the console and the summary quote the lines of its transcript naming the
    error (`Its transcript says:`, `Says:`). The transcript is read only after the child has ended
    and the file has been scrubbed, and every quoted line passes the mask once more. A child still
    running is never read, and neither is a child left running after `-ChildTimeoutMinutes`.
  - Two guards for a slip of the fingers. First, a typed answer holding a colon and, anywhere
    behind it, an `@` is not written to `console.log` at all; the file says `(not logged: the
    answer has a colon before an @, as a password inside an address has)`. This is the shape of
    `user:password@host`, and a password may hold a blank. An answer which is one web address
    keeps its host, with the user name and password in it replaced: `https://***@host/...`.
    Second, the two questions of a credential prompt (the user name, then the password) are
    written to the file only when the prompt is over and the password is known to the mask. So a
    password typed by mistake at the question for the user name, and then entered as the password,
    reads `********` in the file. A prompt given up before its password (Enter at the password, or
    the run stopped) writes none of its answers, only one line saying so. The entry did stand on
    the screen, so change the password all the same.
  - One limit, in plain words: the mask hides the secrets the run was given. A password typed by
    mistake as the answer of any other plain question (pasted at a path question, say) is not one
    of them and is kept as typed. When this has happened: delete `console.log` and change the
    password. `-NoConsoleLog` keeps no console log at all, for a run where the console text must
    not be stored.
  - The mask replaces a secret wherever its text appears, in a path too. A run folder whose path
    holds the very text of a password of the run is printed with this part as `********`, also in
    the command to resume; type the true path then.
  - Before `summary.txt` or `console.log` leaves the organization (a ticket, an e-mail), read it and
    replace the names which must stay private.
- The re-wrapped copies of IdP metadata (section 10.1) hold public material only: a certificate, never
  a key. The key which signs a re-wrapped certificate exists in memory for a moment and is thrown
  away; the identity provider's own private key is never touched. A re-wrapped copy tells the
  appliance to trust the same public key as before, nothing more.

### 15.6 Is this copy of the script the real one?

A copy of the tool changed on its way could steal every password typed into it. A hash proves
something only when it comes from another place than the file: a list lying next to the files was
written by whoever wrote the files. Before the first run of a new package:

1. **The zip of a release.** Its SHA-256 stands in `<zip>.sha256` on the release page of the tool's
   GitHub repository. For a zip passed on by a colleague, take the value from this page, or ask the
   sender for it through a second channel (a chat message when the zip came by e-mail, for example).
2. Compare: `Get-FileHash -Algorithm SHA256 ./UAG-Automated-Deploy-<version>.zip`.
3. **Code, Download ZIP, or a folder received from somebody.** GitHub gives no hash for such a zip.
   Open `SHA256SUMS.txt` of the version on GitHub (the page of its tag, `v<version>`) in a browser,
   and compare the line of `UAG-Automated-Deploy.ps1` with
   `Get-FileHash -Algorithm SHA256 ./UAG-Automated-Deploy.ps1`.
4. **Damaged or missing files.** In the tool folder this command checks every file `SHA256SUMS.txt`
   names, and prints nothing when all are as listed. It says nothing on where the copy comes from:

   ```powershell
   Get-Content ./SHA256SUMS.txt | ForEach-Object {
       $hash, $file = $_ -split '  ', 2
       $found = (Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash
       if ($found -ne $hash) { "differs: $file" }
   }
   ```

5. **Files which do not belong.** The list does not see a file added to the folder, and one added
   file matters: a `uad-settings.json` next to the script names programs and places to every run
   (section 3.7). This command prints each file the list does not name. In a fresh package it
   prints `SHA256SUMS.txt` alone; later also the administrator's own files:

   ```powershell
   $named = Get-Content ./SHA256SUMS.txt | ForEach-Object { ($_ -split '  ', 2)[1] }
   Get-ChildItem -Recurse -File -Force -Name | ForEach-Object { $_.Replace('\', '/') } |
       Where-Object { $_ -notin $named }
   ```

A git clone which converts line endings (`core.autocrlf` on Windows) changes the hash of every text
file, so the check runs on a download, never on such a clone.

An organization which signs its scripts signs `UAG-Automated-Deploy.ps1` with its own code-signing
certificate and runs it under the `AllSigned` execution policy on Windows. Omnissa's `uagdeploy`
package comes from Omnissa's download site, unchanged.

### 15.7 The least the vCenter account may do

The vCenter account of the tool gets the rights of section 7.3 and no more, ideally as a dedicated
account used by nothing else. A stolen password of such an account opens less.

### 15.8 After each run

The audit log records who ran what, when, against which appliances, and with which result. It is
written when `-AuditLog` names a file or a folder, so a standing command line carries
`-AuditLog <folder>`, the same folder every time. Each run folder also keeps its own `run.log` and,
since 0.10.3, its own `errors.log`, `console.log` and `summary.txt`; `-ErrorLog <folder>` is added
only when one error log for every run is wanted in place of the one per run folder. Reading the
audit log after each run is the quickest way to notice a run nobody remembers starting. Old run
folders are deleted as the organization's retention rules say: the three records name the estate
as the exports do.

### 15.9 The sign-in browser

The rows with `AuthMode SAML` are signed in to through a browser the script starts (section 7.5).
By default every sign-in gets a browser of its own. With `-SharedBrowserProfile` or
`-BrowserProfileDir` one browser takes every sign-in of a run. Seven things are worth knowing about
it.

**It is never the administrator's own browser.** The browser of the script runs on a profile made
for it: an empty folder, with no bookmark, no saved password and no open session of the
administrator's daily browser. The run cannot see what the administrator is signed in to elsewhere,
and nothing of the run stays behind in the daily browser. The daily browser itself, with its
windows and its tabs, is never touched. `-BrowserProfileDir` does not change this: it refuses the
profile folder of an installed browser.

**The remote control.** The script steers the browser through a small door the browser opens for
this purpose, its debug port. Think of it as a remote control for the browser. The door is on the
machine itself only (`127.0.0.1`); nothing on the network can reach it. But it has no lock. Any
program running on the same machine, under any account, which finds the door can use the remote
control: drive the browser and read its cookies, the session at the identity provider among them,
and so act as the signed-in administrator. What matters is how long the door is open.

| How the run signs in | How long the door is open | Which port |
|---|---|---|
| The default: a browser per sign-in | Only while a sign-in is in progress: from the moment its window opens until the script has taken the session, seconds to a few minutes. Between two sign-ins nothing is open. | 19843, every time |
| `-SharedBrowserProfile` or `-BrowserProfileDir`: one browser for the run | For as long as the window is: the whole run, which can be hours for a cycle. | A free port chosen for the run, another one in each run |

**Why one browser for the run is a choice, and the shared computer.** This is why 0.10.5 made the
one browser of a run opt-in, after 0.10.4 had made it the default: a door open for hours is asked
for, not given unasked.

- On the administrator's own workstation, or on a dedicated administration machine with nobody else
  signed in, the open door adds no risk: a program running as the administrator could do the same
  without the door. `-SharedBrowserProfile` is a good choice there.
- On a machine several people sign in to at the same time (a jump host, a terminal server), another
  person's program could reach the door. There, leave both switches out. Each sign-in then gets a
  browser of its own, closed the moment the sign-in is done. The price is the password and the
  second factor at every sign-in.
- The script cannot tell which kind of machine it runs on. The administrator decides.

**The script closes only what it opened.** With one browser for the run, the script closes the tabs
its sign-ins opened and no others. A tab the administrator opened in this window before a sign-in
stays open (section 7.5 has the one limit). At the end of the run the script closes the browser it
started, and nothing else on the machine.

**What the profile folder holds, and for how long.** A browser writes its cookies into its profile
folder.

- By default the folder is `uag-cdp-` followed by eight letters and digits, under the temporary
  folder of the system. It lives for one sign-in and is deleted with its browser.
- With `-SharedBrowserProfile` the folder is `uag-saml-run-` followed by random letters and digits,
  under the temporary folder of the system, readable by the current user alone. It holds the
  sign-in session of the run until the run ends. Then the script closes the browser and deletes the
  folder, after a failure and after Ctrl+C too.

Two cases leave a folder behind:

- The folder could not be deleted. For the folder of a run the console says so and names it
  (`[warn] the temporary browser profile of this run could not be deleted: <folder>. ...`). Delete
  it by hand.
- The run was ended from outside (its console window closed, the process stopped). The script had
  no chance to clean up: a browser window open at this moment is still open, and its folder is
  still there. Close the window and delete the folder. A later run with `-SharedBrowserProfile`
  deletes forgotten `uag-saml-run-` folders once they are 12 hours old; a folder whose browser is
  still open is left alone.

**The kept folder.** With `-BrowserProfileDir` the folder is the administrator's and is never
deleted, so what the browser wrote into it lies on the disk between runs.

- Since 0.10.5 the script takes the cookies of the appliances out before it closes the browser: the
  admin session of each appliance the run signed in to. They are of no use to a later run.
- What the identity provider keeps stays, since it is the purpose of the switch: what it remembers
  of the device and, while it lives, its session.
- So think of the folder as a browser left signed in at the identity provider, and no longer as one
  signed in to every appliance as well. Anyone who can read the folder can use what is in it.
- Three cases keep cookies of appliances in the folder all the same: a run ended from outside; a
  browser which did not answer in the few seconds the script gives it (no warning is printed then;
  the closing line of the run names no deleted cookies); and a folder last used by 0.10.4, which
  keeps what 0.10.4 left in it until those sessions end.

Keep the folder in the home folder, on a local disk, never on a share. Let the script make it: it
then limits the folder to the current user. The script takes a folder already there only when it is
empty or an earlier run made it; a folder with other files in it is refused, so the profile of a
real browser cannot be named by mistake. Delete the folder when it is no longer wanted.

**One more word on `-SkipCertificateCheck`.** With this switch the browser of the sign-ins is told
to accept any certificate, and it does so for every site it opens, the identity provider included.
A machine pretending to be the identity provider would not be noticed by the browser. This is one
more reason to keep the switch to the first runs against new appliances.

### 15.10 The settings file and the Admin UI users

- **The settings file holds no secret.** It names folders, files, numbers and the names of vault
  secrets. A key naming a password stops the run, and its value is never printed. Keep the file
  where only the administrators can change it all the same: whoever changes it changes the
  workbook, the package and the vault names a later run reads.
- **The passwords of the `[AdminUserN]` users** are asked for once or read from the vault, kept in
  memory, handed to each child through an environment variable of the child alone, and masked in
  every record. They never reach the INI, the run folder, a log or a command line.

## 16. Support

Unsupported community tool. Author: Dean Flaming. Contributors: Nguyen Kim (the original scripts
the suite grew from), Chad Ingram (testing, and placement discovery, `-RenameOld` and the vCenter
6.x support, taken from Chad's UAG-Replace) and Graeme Gordon (the ideas behind the settings file,
`-Pick` and the passwords of the extra Admin UI users, from Graeme's BulkDeployUAG; ideas only, no
code was copied). Thanks to everyone who tested the tool and sent feedback.

Questions and findings go to the authors through the tool's GitHub repository; `CHANGELOG.md`
records the changes of each release. Documentation of the appliance: <https://docs.omnissa.com/> (Unified Access Gateway, Deploying
and Configuring); the admin REST API: <https://github.com/euc-dev/uag-apis>.

License: the MIT License, copyright (c) 2026 Dean Flaming and contributors (`LICENSE` next to the
script). Omnissa, Unified Access Gateway, Workspace ONE, Omnissa Access and Horizon are trademarks
of Omnissa, LLC; VMware, vSphere, vCenter and OVF Tool are trademarks of Broadcom Inc. or its
subsidiaries. They are named here only as the products the tool works with.

## 17. Coming from an earlier version: what changed since 0.9.0

This section is for an administrator with command lines written for an earlier version. A first-time
reader can leave it out: the other sections describe the tool as it is now.

**The numbers of this guide changed twice.** In 0.11.5 two parts were added: the short path (section
1.1) and the use cases (section 6). The old sections 6 to 15 are 7 to 16 since then, each with its
subsections: the old 8.6, for example, is 9.6. In 0.11.22 this list moved from section 1.2 to the
end of the guide, and the words of the guide moved from 1.3 to 1.2.

Four defaults changed in 0.10.0. A command line written for 0.9.0 or earlier still runs, but behaves
differently in these four places; the right column names the switch which brings the earlier
behavior back.

| What changed | Why | To keep the earlier behavior |
|---|---|---|
| In place, the script asks before a hard power-off of an old VM. With no console (a scheduler) the power-off is declined: no hard power-off happens and the row fails at the shutdown (section 9.9 tells the two cases apart). | A hard power-off cuts the power of a running appliance; a person should say yes to it (section 9.9). | `-ForcePowerOff` |
| The script's own vCenter calls no longer verify the vCenter certificate. | Most vCenter Servers present a certificate the deploying machine does not trust (section 7.1). | `-VerifyVCenterCertificate` |
| Omnissa's `uagdeploy.ps1` is started with `-noSSLVerify`, so OVF Tool accepts any vCenter certificate and no longer stops at a fingerprint question. | The same reason. | `-VerifyVCenterCertificate` (the same switch turns both back) |
| On a console, a missing value is asked for instead of ending the run; with no parameter at all the script starts the guided run. | A first run should not need the parameter reference (section 3.6). | `-NoGuide` |

Three more places where an unchanged command line can end differently since 0.10.0:

- An INI lacking `target` or `ds` is no longer refused when the script can read the missing value
  from the VM being replaced; the network keys of its `deploymentOption` are filled the same way
  (section 11.1). `-NoPlacementDiscovery` brings the refusal back.
- An INI whose Workspace ONE Intelligence sections name settings without a credentials file is
  refused in the dry run in one more case (section 11.2); earlier versions let the deployment fail
  inside the child.
- In place, a VM in vCenter holding the name of a replacement stops its row right before the launch
  (section 9.2), also when it appeared after the dry run.

0.10.1 changes no default, but an unchanged command line can end differently in these places:

| What 0.10.1 does | What to do about it |
|---|---|
| In place, a network key of the INI which the placement discovery cannot fill stops the row in the dry run, before anything is shut down (side by side it stays a warning). | Write the key into the INI, or answer the placement questions on a console (section 11.1). |
| `-Resume` brings back every parameter the run recorded, in every mode, and refuses a resume which contradicts its run: `-InPlace`, `-RenameOld`, `-ManualCutover` or `-ImportAfterDeploy` with the other value, another workbook with other content, a row whose `Fqdn` changed, or `-Only` naming a row the run never had. | Leave the switch out on the resume, or start a new run (Step 6). |
| With no console (a scheduler), an apply of `Deploy` or `Cycle` refuses a row whose child would ask for something: an SNMP community name, a PFX password, the vCenter password of `-OvfToolPrompts`. The dry run warns. | Run the apply on a console, or on Windows give `-ThrottleLimit` above 1 with `-AllowChildPrompts` (section 9.6). |
| A `[General] name` holding a quote of any kind (also a typographic one), a backtick, a `$` or a control character is refused. | Use letters, digits, `.`, `-`, `_` and spaces in the VM name. |
| `-VerifyVCenterCertificate` predicts OVF Tool's fingerprint question for every row with a `vi://` target, so on Windows the children of such a run stay in this console. | Add `-AllowChildPrompts` for the windows (section 7.1). |
| The import's admin SAML guard also refuses a file which turns admin SAML off on an appliance which has it on, in `Import` and in the import of a `Cycle`. | `-AllowAdminSamlChange`, after reading section 10. |
| Under `-SkipCertificateCheck` the session cookies of one SAML appliance are never tried on another: each appliance gets its own browser login. | Nothing; expect one sign-in per appliance (section 7; with `-SharedBrowserProfile` as tabs of one window). |
| A workbook with no row holding an `Fqdn` ends with exit code 2 (it was 1). An `-Only` name matching no row is warned about. | Scripts reading the exit code treat 2 as "nothing selected". |

0.10.2 changes no default either. A fleet in one vCenter Server, with identity-provider metadata the
appliance accepts, runs as before. An unchanged command line can end differently in these places:

| What 0.10.2 does | What to do about it |
|---|---|
| A run whose INIs name two or more vCenter Servers no longer sends the one vCenter credential to all of them unasked. On a console the script asks once per server. With no console (a scheduler) the run stops before any login, in the dry run too. | Answer the questions, or name each server in `-VCenterCredentialByHost` (section 7.4). |
| `Deploy` and `Cycle` stop on an INI which turns admin SAML on while the metadata of its identity provider carries a signing certificate marked CA:TRUE, when the OVA is 26.06 to 26.09.0 (since 0.11.17 an OVA of 26.09.1 or later deploys it as it is, with one warning). On a console the script asks once whether to use a re-wrapped copy. | Answer `yes`, or add `-RepairIdpMetadata` (section 10.1). |
| `Import` with `-AllowAdminSamlChange` refuses a file which changes the admin SAML sign-in with such metadata, on an appliance of 26.06 to 26.09.0. | The same consent: `-RepairIdpMetadata` (section 10.1). |
| In place with `-NoPlacementDiscovery`, a network key missing in the INI stops the row in the dry run. | Write the network keys into the INI, or leave `-NoPlacementDiscovery` out (section 11.1). |
| The line naming several vCenter Servers reads `vCenter logins: <host:port> (user '<a>'), <host:port> (user '<b>')`, and `Verify` prints the vCenter line too. | Nothing. A script reading the console text follows the new form. |

0.10.3 changes what the administrator sees and finds, not what a run does to an appliance. Two
things drove it. The console of a long run was a wall of words. And after a failure the reason was
on record, but in one of six files. So the console is now laid out in sections, and every run folder
holds three more files. One switch is new, `-NoConsoleLog`. An unchanged command line can end
differently in these places:

| What 0.10.3 does | What to do about it |
|---|---|
| The console output comes in sections, each with a title and a rule; the facts of each row stand in tables, the steps in lists, and a warning shared by several rows is said once (section 5, "How a run looks on the console"). | Nothing for a person. A script reading the console text follows the new forms shown there. |
| The error log is on by default: `errors.log` in the run folder. It needed `-ErrorLog` before. A dry run has no run folder and writes none. | Nothing. `-ErrorLog <path>` still names another file, and then no `errors.log` is written. |
| Every run folder gains `summary.txt` (the run on one page) and `console.log` (what the console showed). | Open `summary.txt` first after a run. Add `-NoConsoleLog` when the console text must not be kept. Treat both as internal, like the rest of the run folder (section 15.5). |
| After a `-Resume`, `results.csv` and `results.json` hold the steps of the whole run, with a tenth column `Process` (`this` or `earlier`). They held the steps of the resume alone. | A program reading the results keeps the rows it wants by `Process`. |
| The closing figures stand one per line under `Done.`, with new labels (`Steps OK or skipped`, `Steps failed, not settled or with differences`, ...). | A script reading the old one-line form follows the new labels (Step 6). |
| A run with a row not done ends with the section `What failed`, and a stopped run with `Run stopped`. | Read it: it names the file to open and the command to resume. |
| A cycle asks for its browser sign-ins block by block, right before the exports of each block. It asked for all of them before the first block. | Somebody is at the console at the start of every block holding a row with `AuthMode SAML` (Step 5). |
| A cycle whose selected rows all use `AuthMode SAML` no longer asks for the UAG local admin. | Nothing on a console. An unattended caller which piped an answer for this prompt removes it: the answer would be taken by the next prompt. |
| A resumed `Deploy` or `Cycle` opens its plan with a table of where each row stands, and its confirmation reads `About to CONTINUE the run started ...` with what is left. | Nothing: the phrase to type is the same as before. |
| In place, a replacement deployed a second time (after the first one was found off or gone) is verified and imported again. Earlier versions could pass over both steps. | Nothing. Expect the two steps to run again on such a resume (section 9.2). |
| PowerShell's own progress bars are off for the run. | Nothing. OVF Tool's progress lines are unchanged. |

0.10.4 changes how the browser sign-ins of a run work, for the rows with `AuthMode SAML`. A fleet
signed in to with the local admin runs as before, but for one more line in a checklist and fewer
password questions on a resume. Three
parameters are new: `-BrowserProfileDir`, `-FreshBrowserProfile` and `-NoBell`. An unchanged
command line can end differently in these places (0.10.5 changed three of them again; the table
after this one says how):

| What 0.10.4 does | What to do about it |
|---|---|
| One browser window can take every sign-in of a run and stay open until the run ends. The first sign-in asks for the password and the second factor; the later ones open as tabs and close by themselves, where the identity provider lets them through (section 7.5). In 0.10.4 this was the default; since 0.10.5 it is asked for with `-SharedBrowserProfile`. | Add `-SharedBrowserProfile` to get it. Without the switch every sign-in opens and closes a browser of its own, as before 0.10.4. |
| The console rings its bell right before a browser sign-in opens, and when the question of the next line waits. | Nothing. `-NoBell` turns the bell off. |
| A browser sign-in nobody finished within 5 minutes no longer fails its row at once. On a console the script asks `Open the browser login for <host> again? (yes/no)`, and the run waits for the answer (since 0.10.5 for 10 minutes). | Type `yes` and sign in, or `no` to let the row fail as before. `-NoGuide` keeps the earlier behavior: no question. |
| With one browser for the run, the browser is steered through a local port open for the whole run, another port in each run. Without it the port is 19843, open during a sign-in only, as before 0.10.4. | Read section 15.9 before running SAML rows with `-SharedBrowserProfile` on a shared machine. |
| `-Browser` with a name the script does not know stops the run before any work and lists the names it knows. `Brave`, `Vivaldi`, `Opera`, `Arc` and the path of a browser's program are taken now. | Correct the name, or give the path (section 7.5). |
| On Linux a browser is found without a question. Before, every sign-in asked for the path of a browser. | Nothing. |
| A resume signs in with the browser of its run: `-Browser`, the kind of profile (`-SharedBrowserProfile`, `-BrowserProfileDir`, `-FreshBrowserProfile`), `-NoBell` and, since 0.10.5, `-SignInAnswerMinutes` come back from the manifest. | Give the parameter again on the resume to change it. |
| A resume of `Deploy` or `Cycle` asks only for the passwords the rest of the run needs. With no deployment left it asks for no root and no UEM password, and for the admin password only when a deployed appliance is signed in to with its local admin. Before, every resume asked for all of them. | Nothing. Expect fewer questions on such a resume (Step 6, "What a resume asks for"). A script answering the prompts in a fixed order must follow. |
| `-BrowserProfileDir` takes an existing folder only when it is empty or an earlier run of this script made it. | Name a new folder and let the script make it (section 7.5). |
| A yes or no question, and the confirmation phrase, write only their own answers into `console.log`; anything else typed there reads `(not logged: not an answer to this question)`. | Nothing. |
| With `-RetireOld`, the retirement checklist has one more line, its last: a security workaround applied on the console of the old appliance is not in the new one. | Read section 12, "A workaround applied on the console does not survive a redeploy", and apply the workaround to each new appliance. |

0.10.5 changes the sign-in browser once more, for the rows with `AuthMode SAML`. One browser for
the whole run is now a choice and no longer the default. The reason is the local port through
which the script steers the browser: with one browser for the run it stays open for the whole
run, and a default should keep such a port closed (section 15.9). Two parameters are new:
`-SharedBrowserProfile` and `-SignInAnswerMinutes`. An unchanged command line can end differently
in these places:

| What 0.10.5 does | What to do about it |
|---|---|
| By default every sign-in opens a browser of its own again, on a new, empty profile, and closes it right after. Every sign-in asks for the password and the second factor, as before 0.10.4. One browser window for the whole run is asked for with `-SharedBrowserProfile`. | On the administrator's own workstation, add `-SharedBrowserProfile` for one sign-in per run (section 7.5). On a machine several people sign in to, leave it out (section 15.9). `-BrowserProfileDir` works as in 0.10.4: one browser for the run, on a kept folder. |
| `-FreshBrowserProfile` names the default now. Given together with `-SharedBrowserProfile` or `-BrowserProfileDir`, it stops the run before any work. | Take one of the two out of the command line. |
| The local port of the sign-in browser is 19843 again by default, open only while a sign-in is in progress. With `-SharedBrowserProfile` or `-BrowserProfileDir` it is another port in each run, open for the whole run. | A local firewall or monitoring rule written for 19843 matches the default again. |
| The question after a sign-in nobody finished (`Open the browser login for <host> again? (yes/no)`) waits 10 minutes for its first key. Then the sign-in is not opened again and the row fails, as before 0.10.4. In 0.10.4 the question waited with no time limit. | Be at the console within 15 minutes of a sign-in opening (5 minutes of the sign-in, 10 of the question). `-SignInAnswerMinutes <n>` sets another time; `0` waits with no limit (Step 5). |
| With one browser for the run, a tab open in its window before a sign-in stays open. 0.10.4 closed every tab of this window but its own page. | Nothing. The administrator's own browser windows were never touched, and are not now (section 7.5). |
| With `-BrowserProfileDir`, the cookies of the appliances are deleted from the folder at the end of the run, and the closing line says so. What the identity provider keeps in the folder stays. | Nothing. Keep the folder private as before (section 15.9). |
| A resume of `Deploy` or `Cycle` prints the warnings of an INI only for the rows with a deployment left. One line names the rows whose warnings are left out. | Nothing. The warnings stand in `console.log` and `errors.log` where the row was deployed (Step 6). |
| A resume of a run started with 0.10.4 and no profile parameter signs in with a browser per sign-in. | Add `-SharedBrowserProfile` to the resume to keep one browser for the rest of the run (Step 6). |

0.10.6 follows the first live `-Mode Deploy` of appliances whose INI turns admin SAML on. It has no
new parameter. An unchanged command line can end differently in these places:

| What 0.10.6 does | What to do about it |
|---|---|
| In `-Mode Deploy`, the browser sign-in on a new appliance whose INI turns admin SAML on opens at the `Fqdn` of the row when it is a name, and the seven checks run there. Before, both used the management address of the INI, and an identity provider which knows the appliance by its name refused the sign-in. | Make sure the `Fqdn` of such a row resolves to the management address of its INI. The wait for the admin service still uses the address, and the appliance behind the name must report this address, else the row fails before any check (Step 3). |
| The column `VerifyAt` of the validation table shows the name for such a row, and one note per row says so. | Nothing. A script reading this column finds a name where an address stood. |
| The question after a sign-in nobody finished (`Open the browser login for <host> again? (yes/no)`) stands on the console at once. Before, it showed only once a key was pressed. | Nothing. The answer and its time limit are unchanged. |

0.10.7 takes hand work out of a deployment. It has no new parameter. An unchanged command line can
end differently in these places:

| What 0.10.7 does | What to do about it |
|---|---|
| A `NewName` cell different from the `name=` of the INI names the VM (section 4.1). Before, the dry run stopped and asked for the two to be equal. | Read the column `New VM` of the dry run before `-Apply`. A cell filled by habit with another name now decides the VM name: clear it, or keep it on purpose. |
| `-Mode Verify` looks for the VM of check 1 under the `NewName` of its row when the cell is filled. | Nothing, when the VM was deployed by this script under this name. Clear the cell when the VM carries the name of the INI. |
| `apiServerPassword=*****`, the line of every Admin UI export, draws no warning, and an INI holding it can be prepared (section 11.1). Before, it read as a password: a warning, and a refusal as soon as the script had to fill a key. | Nothing. A real password in such a line still draws its warning, and is left out of the prepared copy. |
| A cycle with `-ImportAfterDeploy` prints one note in its plan and, per row, the settings of the INI the import will set back to the value of the old appliance (section 9.5). | Read the list of each row before the confirmation phrase is typed for the next run; nothing is refused on it. |

0.10.8 lets one INI serve several appliances. It has no new parameter. An unchanged command line can
end differently in these places:

| What 0.10.8 does | What to do about it |
|---|---|
| A workbook column headed `[Section] key` (for example `[General] ip0`) sets this key for each row whose cell is filled (section 4.4). Before, such a column was named under `columns ignored` and did nothing. | A workbook carrying such a column by chance now applies it: read the `Prepared INI for <Name>` lines of the dry run, or rename the column. |
| Two rows may name one INI. Before, the dry run stopped with `INI listed more than once`. | Nothing. Two rows left on one VM name or one address still stop the dry run. |
| `-Mode Verify` reads the INI with the `NewName` and the override columns of its row applied. | Nothing: the checks now compare against what the row deployed. |

0.11.0 deploys a row from an export, with no INI made by hand. It has two new parameters
(`-BaselineFolder`, `-SaveBaseline`) and one new column (`CloneFrom`). An unchanged command line can
end differently in these places:

| What 0.11.0 does | What to do about it |
|---|---|
| A `Deploy` or `Cycle` row whose `IniFile` is blank deploys from an export of its appliance when one is found (section 4.5). Before, the dry run stopped with `IniFile is blank`. | A row left blank by mistake now gets a plan: read the dry run, and its note `deploys from the baseline of <Name>`. With no export of the row the dry run still stops, with a new text. |
| A workbook column named `CloneFrom` is read. | Nothing, unless a workbook carried a column of this name for another purpose: rename it. |

0.11.1 follows Unified Access Gateway 26.09.1 (section 12, "UAG 26.09.1 and this script"). It has no
new parameter. An unchanged command line can end differently in these places:

| What 0.11.1 does | What to do about it |
|---|---|
| Check 3 of the verification compares the patch level too. An appliance reporting `26.09.0` fails against the `26.09.1` OVA of its row, with `the release is the one expected and its patch level is not`. Before, both read as release 26.09 and the check passed. | Nothing for a row deployed from the OVA it names. A `-Mode Verify` against an INI still naming the OVA of the release before fails check 3 for an appliance upgraded since: name the new OVA in the INI, or pass `-ExpectRelease`. |
| `-ExpectRelease` takes `YY.MM.P` (`26.09.1`) next to `YY.MM`. | Nothing. `26.09` compares the release alone, as before. |
| `-Mode Verify` of a row whose INI has no `source=` line reports check 3. Before, the row failed with `Cannot bind argument to parameter 'Path' because it is an empty string`. | Nothing. Pass `-ExpectRelease` to give such a row a release to compare. |
| The last line of the retirement checklist follows the OVA of the row (section 12). | Nothing. |
| The refusal of a quoted INI value names `UAG-14474`. | Nothing: the rule is the same. A script reading this line follows the new text. |

0.11.2 lets a `Deploy` finish in service (Step 3, "Into service"). It has three new switches
(`-IntoService`, `-StayQuiesced`, `-InService`). An unchanged command line can end differently in
these places:

| What 0.11.2 does | What to do about it |
|---|---|
| An apply of `-Mode Deploy` on a console asks one question more, before its plan, when a selected row boots quiesced (`quiesceMode=true` in its INI): `Put each new appliance into service once it is verified? (yes/no)`. | Answer it, or give `-IntoService` or `-StayQuiesced` on the command line. Piped answers written for 0.11.1 need one line more. With no console, with `-NoGuide` and in a dry run nothing is asked and the appliances stay quiesced, as before. |
| A resume of a `Deploy` run with no decision on record asks the same question once. | The same. Every run folder written before 0.11.2 is such a run. |
| The last lines of a `Deploy` are new: a line `Rows: ...`, and a `Next:` line which follows the result and types out the command putting quiesced appliances into service. The line on temporary credentials is gone. | Nothing. A script reading the last lines follows the new texts (Step 3). |
| `-CutoverWaitSeconds` is read by `-Mode Deploy` with `-IntoService`. Before, a `Deploy` printed `[ignored]` for it. | Nothing. |
| `What failed` of a `Deploy` says `nothing is to be fixed` for a sign-in nobody finished. | Nothing: resume and sign in. |

0.11.3 adds the VM folder to the placement discovery (section 11.1). It has no new parameter. An
unchanged command line can end differently in one place:

| What 0.11.3 does | What to do about it |
|---|---|
| A row whose INI lacks `target` and names no `folder` gets `[General] folder` in its prepared INI when the VM being replaced sits in a VM folder: the new VM is created in this folder. Before, it was created at the top level of the datacenter. | Nothing when the new VM belongs next to the old one. To put it elsewhere: name the folder in the INI (`folder=`), or in a workbook column headed `[General] folder`, or answer `n` at the placement question and choose from the list. An INI with its own `target` is not affected. |
| The placement shown on a console has one line more (`VM folder  : ...`), and the numbered lists have one list more. | Piped answers written for the lists of 0.11.2 need one answer more, after the cluster (and the host): the number of the VM folder, or `0` for the top level. A datacenter with no VM folder asks nothing. |

0.11.4 corrects three console texts and changes nothing a run does. It has no new parameter. A
script reading the console finds three differences:

| What 0.11.4 prints | Before |
|---|---|
| The plan of a resumed `Deploy` or `Cycle` with no deployment left has no `Children:` line, and a resumed cycle block whose rows are all deployed has none under its title. | The line said how the children run (`Children: up to 4 at a time in separate windows; ...`) though no child was left to run. |
| The lines of an un-quiesce stand in the order of the events: `quiesceMode set to false`, then the wait (`Waiting for the appliance to settle ...`, `Settled after <n>s: ...`), then `overall status RUNNING` and the answer of the health URL. | `quiesceMode set to false` printed below the lines of the wait. |
| `intent from <ini>: services VIEW, WEB_REVERSE_PROXY (3), TUNNEL_GATEWAY; ...`: each edge service once, the number of its instances behind it. | The name once per instance. |

0.11.5 changes four console texts and nothing a run does. It has no new parameter. A script
reading the console finds four differences:

| What 0.11.5 prints | Before |
|---|---|
| The `Prepared INI for <Name>` block of a dry run stands in groups by where each value came from (`From the NewName column:`, `From VM <name> (<datacenter>, <cluster>, ...):`, `From the workbook column [General] ip0:`), each key and its value in two columns below (section 11.1). | One sentence per key, `<key>: <where the value came from> -> <value>`, wrapped across lines. |
| In the vCenter table of the pre-flight, `Name free` reads `yes` in green and `no` in red. With the colors off (`-NoColor`) the table is plain, as before. | Plain. |
| The answer typed at a question shows green on Windows too. | White on Windows. |
| The lines of a browser sign-in (`Opening browser for SAML authentication...`) and of the wait for an appliance to settle stand two blanks under the line of their row. | Flush left, or two blanks in. |

0.11.6 closes gaps found by going through the use cases of section 6. It has no new
parameter. An unchanged command line can end differently in these places:

| What 0.11.6 does | What to do about it |
|---|---|
| A side-by-side cycle refuses a new VM named like the VM it replaces (`VmName`, else `Name`; letter case ignored), with or without `-AllowOverwrite` and under `-NoVCenterCheck` too, also when vCenter holds no VM of this name. Every cycle refuses a new VM named like the old VM of another enabled row, whatever `-Only` and `-Environment` select; a row whose INI targets another vCenter Server takes no part. Under `-NoVCenterCheck` the workbook is the one guard left, so there every row with a `Name` counts, enabled or not, and a row outside the run also with the name it gives the VM of its own deployment (a filled `NewName`, else `name=` of its INI). Before, only the vCenter lookup stood in the way: `-AllowOverwrite` turned its refusal into a warning, `-NoVCenterCheck` looked no name up, and OVF Tool then powered off and deleted the serving appliance. A resume of a run folder holding such a row is refused the same way. | Give the new VM a name of its own (`NewName`); or rename the old VM in vCenter first and name it by its new name in `VmName` (section 6.2); or replace in place with `-RenameOld` (section 9.8). The refusal lists the ways on for its case, for example the `VmName` cell of the other row (section 13.4). |
| In a cycle `-AllowOverwrite` replaces only a VM which is powered off. A running VM under a new name stops the dry run whatever the switch: side by side it may be an old appliance the workbook names otherwise than vCenter does, and in place it is another VM than the one the cycle shuts down. In place the switch still covers the old VM of the row itself (a replacement under its name) and the VM a restore of the row recorded. The guard before each in-place launch applies the same rule; before, it let every VM pass with the switch. In a run with `-RenameOld` no line advises `-AllowOverwrite` any more, since the two switches exclude each other. | Choose another name, or power the VM off first when it may go. |
| In place, the shutdown step looks once more for a VM under the new name before it drains or shuts anything down. A VM the guard before the launch would stop ends the row there: `[not shut down] not shut down: the guard before the launch would stop '<vm>' (a VM holds its name), so the old appliance '<old>' keeps serving`. The row reads `failed` at `guard`, its shutdown `skipped`, and a rename of `-RenameOld` is taken back. Before, the old appliance was shut down first and powered on again by the restore. | Rename, remove or power off the VM in the way, as the `[FAILED]` line under it says, then `-Resume`. |
| A resume refuses a row whose replacement its run launched under another VM name than the plan names now (the `NewName` cell or the `name=` of the INI changed since, for a row the run holds no prepared INI for), a row already done included. A resume finds the replacement by this name; in place a changed name made it call the running replacement absent and power the old VM on beside it, on the same addresses. | Put the name back, or start a new run. |
| On a resume of a cycle, a VM under the new name counts as the VM the earlier attempt of the row left only when the run folder shows a launch for the row (its child record, its transcript or its launch copy), and in place only when a restore of the row recorded this VM. Before, a resume took any VM under the name for it. | When the line names a VM the run did not make: rename or remove it in vCenter, or, once it is powered off, pass `-AllowOverwrite` (not with `-RenameOld`). |
| A VM folder named in an INI (`folder=`) or in a column `[General] folder` is looked for in vCenter in the dry run. A folder vCenter does not hold, or one the vCenter account cannot see, stops the dry run; a folder the script cannot check is a warning (section 11.1). | Create the folder first, or correct the path the error names. |
| A row with a blank `IniFile` and no baseline passes over a run folder whose export was made with `-Redact` or `-AdminUIINI`, whose export of the row did not complete, or whose records cannot tell; one note names each. Before, the newest export of any run folder was taken. | Save a baseline once: `-Mode Export -SaveBaseline` (section 4.5). |
| Three new warnings in the dry run: a cycle row whose new appliance starts in service; a `Deploy` nobody can answer for (no console, or `-NoGuide`) whose INI turns admin SAML on; a cycle row signed in to with the local admin whose INI turns admin SAML on (with no console said once more before the first block). The two about admin SAML name the step the row stops at. With no console a cycle also warns, right after the export of a row, when its import (`-ImportAfterDeploy -AllowAdminSamlChange`) turns admin SAML on on the new appliance. | Read them; nothing is refused. Sections 13.2, 13.3 and 13.6 say what each means. |
| In a cycle the line `quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; ...` is a note, and it ends with what the cycle does (`the cut-over un-quiesces it after its checks`, in place `the cycle puts it into service after its checks`). Before, it was a warning advising a step the cycle takes itself. A `Deploy`, and a side-by-side cycle with `-ManualCutover`, keep the warning. | Nothing. As a note the line is no longer written to `errors.log`. |
| A cycle probes the health URL each appliance holds, each on its own address: the `healthCheckUrl` of the new appliance, read through the session the row already has, and of the old one, read from its export of the run, each on the `ip0` of its appliance. Of a setting which is a full URL only the path and query are probed there, with one note. Should both URLs still be one, the cut-over stops before anything is changed. When the two settings name different paths, a warning says so before the un-quiesce; nothing stops. A failure at the old appliance once the new one answers 200 says the new appliance is in service and what became of the old one. A user name or a password inside a health URL shows as `https://***@host/...` in every line and record. Before, a cycle probed `/favicon.ico` whatever the setting. | Nothing for an appliance with the default. After the warning: give both appliances the same setting, or check the monitor of the pool. After a failure at the old appliance: `-Resume` reads both quiesce states and finishes the cut-over (section 9.4). |
| `-Environment Default` selects the rows whose `Environment` cell is blank. | Nothing, unless a run counted on leaving them out. A resume of a run started earlier never takes such a row in (two rows below). |
| A resume takes back the sheet (`-WorksheetName`), `-AllowNewest`, the output folder of `Deploy` and `Cycle` and the names of the vault secrets, and reads a vault secret where the rest of the run needs it. A vault name comes back only from a run folder restricted to the current user at the time of the resume; from any other (on a share, reached as a link, open to another account) one note names the vault parameter to give again, and the resume asks as it would with no vault. The name of the local admin secret is recorded once the secret was read. A secret the computer of the resume cannot read is asked for on a console, after one note. Only with nobody to ask (no console, or `-NoGuide`) does the resume stop, and its error names the vault parameter (Step 6). Every vault name prints as `(name hidden)` since 0.11.9 (below). | On a console: answer the question. For a run nobody watches: keep the run folder on a local disk, private to the account of the run; unlock the vault first, or give the vault parameter again with a secret this computer can read. |
| A resume keeps to the rows of its own run. A row selected now which the run never had (a row added to the workbook, a row with a blank `Environment` cell now read as `Default`) is left out with one note. A row of an `Import` with no export file in the source of the run is reported as `SKIPPED` again, as on a fresh run and in 0.11.5. Another sheet given with `-WorksheetName` is refused before anything is done, and so is a resume of an `Export` given `-Redact`, `-AdminUIINI` or `-NoIni` with another value than its run. | Start a new run for the rows left out. Leave `-WorksheetName` and the three export switches out of a resume. |
| A resumed `Export`, `Verify` or `Import` asks for the UAG local admin, or reads its vault secret, only while a row with `AuthMode` JWT or Basic is still to do. With `-NoVCenterCheck`, a resumed `Deploy` or `Cycle` with no deployment left asks for no vCenter credential: under the switch the credential serves only the deployments still to run, and a child the stopped run left is judged from its transcript alone. Without the switch, a resume with nobody to ask, no deployment left and no vCenter credential stops with a text of its own (`A resume takes a vCenter credential while a row is not done, ...`, Step 6). | Nothing. Piped answers written for these two prompts are no longer read in such a resume. For a resume nobody watches, pass `-VCenterCredential`. |
| On a resume, the export a row with a blank `IniFile` and no baseline deploys from is the newest of a run started before the run being resumed, by the start each `manifest.json` records, and no longer by the names of the run folders. A row whose source is no longer found (its kept INI, or the export its dry run read, deleted since) deploys the INI its run prepared, with one note, when the run folder holds exactly one. A prepared INI reused this way, as every prepared INI on a resume, does not take a column added to the workbook since: one warning names each key the row sets and the copy lacks. | Nothing. Section 4.5 and Step 6 say what each note means. |
| The guided run of an `Export` asks one question more: `Keep this export as the baseline of each appliance? (yes/no)`. Only the whole word `yes` keeps it. | Piped answers written for 0.11.5 need one line more: `yes` or `no`. |
| The pre-change backup of an import is the complete export, whatever `-NoIni`, `-NoCertificates`, `-NoSamlMetadata` or `-SamlSpHostName` say. Before, these switches shaped it while the run called them ignored. | Nothing: the backup is the rollback, and it is now always complete. |
| Notes and help texts say what the code does: the notes of `-VCenterCredential` with `-NoVCenterCheck`, of `-StayQuiesced`, of `-CutoverWaitSeconds` (also in a `Deploy` with neither `-IntoService` nor `-StayQuiesced` whose one question is not asked), of `-NoPlacementDiscovery` and of `-NoAddressProbe` in place, of `-NoVCenterCheck` and of `-AllowOverwrite` with it in a cycle; the line of the drain (`<url> answered 503 after <n> s (out of the pool)`); the detail of an import whose PUT got no answer the script could read; the help of `-NoIni`, `-ExpectRelease`, `-NoAddressProbe`, `-AllowOverwrite`, `-SecretName`, `-RootSecretName` and `-AdminSecretName`, and of the paragraphs on the run folder and the cut-over. | Nothing. A script reading the console follows the new texts. |

0.11.7 checks the name of a new VM in the VM folder it goes to, no longer in the whole vCenter
(section 6, "One rule on names"). It has no new parameter. One reading behind it is not proven in
the lab yet: OVF Tool is read as replacing a VM of the name in the folder of the new VM only.
Every line resting on it says `not yet proven in the lab`; `NOT-YET-PROVEN.md`, item 117-1,
says what would prove it. An unchanged command line can end
differently in these places:

| What 0.11.7 does | What to do about it |
|---|---|
| A VM of the new name in another VM folder no longer stops the dry run. `Name free` reads `yes (N elsewhere)` in green, and one line per row names each such VM, its power state and where it sits (`in another folder of datacenter '<dc>'`, or `in another datacenter`). Such a VM is never replaced, `-AllowOverwrite` or not, and never named on the `REPLACES` line. A VM of the name in the folder the new VM goes to is judged as before. On vCenter 6.5 to 6.7, and whenever the folder cannot be read without a doubt, the whole vCenter decides, as before, and one line says why. | Until the reading is proven on a live system (`NOT-YET-PROVEN.md`, 117-1), give new VMs names no other VM of vCenter carries where a VM must not be lost. |
| In place, a replacement under the name of the VM it replaces needs no switch when the old VM sits in another VM folder than the one the replacement goes to: the old VM is neither renamed nor deleted, and stays powered off as the rollback under its own name (section 6.7). Two VMs carry the name afterwards. | Delete or rename the old VM after the soak period: the next in-place cycle of the row stops at two VMs of one name, and its refusal says where each sits. |
| Right before each launch of a row let through on the per-folder ground, in every mode, the name is looked up again in its folder, resolved anew. A folder renamed, moved or gone since the dry run stops the launch, or makes the whole vCenter decide. The in-place guard tries three times 5 s apart. A stop writes the step `guard` as failed, and nothing is launched. | Check the folder in vCenter, then `-Resume`. |
| After each deployment, the VMs of the name kept in other folders are read again by their ids. One gone, changed or unreadable fails the new step `untouched` and stops every later deployment and shutdown of the run; the exit code is 1. A resume of the run then checks every name in the whole vCenter. | Check in vCenter who removed or changed the VM (section 13.6). Removed by hand: `-Resume`, and give a row whose name a VM in another folder holds a name of its own, or start a new run. |
| Check 1 tells the new VM apart from a VM of the same name elsewhere by its vCenter id, and its line says how (`new since the launch`, `the VM this run identified after its launch`, `the one of them in <folder>`). A single VM of the name which the folder of the new VM does not list is never taken for it: check 1 fails with `not told apart: ...` when it runs. The in-place restore never powers the old VM on beside a running VM of the replacement's name it cannot rule out, a single one outside the folder included. `-Mode Verify` picks among several VMs of one name by the folder the INI names. | Nothing. `vcenter.json` of a verification lists every VM of the name and how the VM was chosen. |
| A deployment stops when its prepared INI is gone, or names another VM, folder, vCenter or datacenter than the checks of the run judged. | Run the dry run again, or `-Resume`. |
| A VM the run kept in another folder for a row is never replaced on its run folder, `-AllowOverwrite` included: a resume which finds it in the way refuses the row and advises renaming or removing it, or another name for the new VM. A resume of a `Deploy` reads the kept VMs of every row before any launch and launches nothing for a row whose earlier child may still run (`[not launched] ...`). A resume of a `Cycle` refuses `-NoVCenterCheck` while the run keeps VMs in other folders. | Let an earlier child end before the resume; leave `-NoVCenterCheck` out of the resume of such a cycle (section 13). |
| The refusal of two VMs under the old VM's name, the checks of `-RenameOld`, the texts of the restore, the retirement checklist and the startup notice (both VMs by id and folder when they share a name), the placement note and the help have new words. | Nothing. A script reading the console follows the new texts. |

0.11.8 adds three features (sections 3.7, 4.6 and 11.3). `-Pick` is off until it is asked for;
the settings file next to the script and the `[AdminUserN]` passwords are not. An unchanged
command line can end differently in these places:

| What 0.11.8 does | What to do about it |
|---|---|
| A file `uad-settings.json` next to the script is read by every run, and one with a key the script does not know, or a key naming a password, stops the run before any work (section 3.7). | Correct the file, or pass `-NoSettingsFile`. |
| A row whose INI adds Admin UI users in `[AdminUser]` or `[AdminUserN]` sections: with the 26.09 package the script asks for their passwords before the first child (or reads them from `-AdminUserSecretName`), no longer the child; a dry run with no console or with `-NoGuide` stops on a user with no vault secret (section 11.3). | Give `-AdminUserSecretName` for an unattended run. |

0.11.9 changes two things (sections 3.6, 3.7 and 15.1). An unchanged command line can end
differently in these places:

| What 0.11.9 does | What to do about it |
|---|---|
| The name of a vault secret (`-SecretName`, `-RootSecretName`, `-AdminSecretName`, each entry of `-AdminUserSecretName`, from the command line, the settings file or a resume) prints as `(name hidden)` in every line and record of the run; `manifest.json` alone keeps it, for a resume. The user names of `-AdminUserSecretName` stay visible. | Nothing. Add `-ShowSecretNames` to see the names of the secrets the vault has read (a name the vault could not read stays hidden: it may be a password typed into the wrong parameter); a resume shows them as its run did when its run folder is restricted to the current user, else one note says the switch was not taken back. A script reading the console follows the new texts. |
| An error of the vault naming the secret reads `-RootSecretName: The secret (name hidden) was not found.` (the parameter first, for an Admin UI user with the user: `-AdminUserSecretName (user 'alice'): ...`), where 0.11.6 to 0.11.8 printed `The secret ******** was not found.` for a name of the command line. | Check the name given to this parameter in the vault (`Get-SecretInfo`). `-ShowSecretNames` does not print a name the vault could not read. |
| The command line of a guided run given a vault name leaves the parameter out, with one note. | Pass the parameter again with its name, or add `-ShowSecretNames`. |
| The rows question of the guided run selects exactly the rows chosen: a row sharing the INI of a row chosen no longer runs with it, and the command line then carries `-Pick` in place of `-Only`, with one note (section 3.6). | Nothing. |

0.11.10 changes no run. The package carries the MIT License (`LICENSE`, copyright Dean Flaming and
contributors), `-Help` names it on its ABOUT page, and the Word and PDF forms of this guide have a plain, unbranded look (section 16).

| What 0.11.10 does | What to do about it |
|---|---|
| The ABOUT page of `-Help` names the license and the trademarks, and the disclaimer and the notice of every run name the authors in the plural. | Nothing. A script reading the help follows the new lines. |

0.11.11 changes no run. A known defect of the appliance is named by the id of Omnissa's release
notes (`UAG-14474`, `UAG-14582`), and `NOT-YET-PROVEN.md` lists each reading not yet proven
on a real system, with what would prove it.

| What 0.11.11 does | What to do about it |
|---|---|
| The refusal of a quoted INI value, the warning of a CA:TRUE IdP signing certificate and the help name `UAG-14474` and `UAG-14582`; the warnings on the boolean spellings of `[General]` and on `quiesceMode=true` end without an id; a console line naming a reading not yet proven cites `NOT-YET-PROVEN.md` and the id of the item. | Nothing: every rule is the same. A script reading the console follows the new texts. |

0.11.12 changes no run. The ABOUT page of `-Help`, the customer README and this guide credit one
author and three contributors, each for what each gave
(section 16).

| What 0.11.12 does | What to do about it |
|---|---|
| The ABOUT page of `-Help` names the author and the three contributors and the date of 0.11.12. | Nothing. A script reading the help follows the new lines. |

0.11.13 to 0.11.21 change little for an unchanged command line; one of the changes takes a refusal
away:

| What changed | What to do about it |
|---|---|
| 0.11.14: the dry run of `Deploy` and of a cycle warns when an INI turns admin SAML on and leaves `signAuthNRequestWithAdminCert` missing, empty or neither `true` nor `false`. | Name the value the identity provider expects (section 13.3). |
| 0.11.15: the dry run warns about a Blast or Tunnel URL of `[Horizon]` with a path or a query after its host and port. The package of 26.09 stops the deployment at such a value and asks for another. | Read section 13.3: the value without its path or query, or a module which takes it. |
| 0.11.17: the repair of the metadata of the identity provider covers 26.06 to 26.09.0 only. For an OVA or an appliance of 26.09.1 or later a certificate marked CA:TRUE is deployed and imported as it is, where 0.11.16 refused the row or re-wrapped the certificate; the dry run gives one warning per row. | Nothing. A fresh deployment of 26.09.1 with such a certificate is not yet proven in the lab (section 10.1; `NOT-YET-PROVEN.md`, 1116-1). |
| 0.11.20: on Windows a run folder restricted to the current user reads as restricted. Before, no resume on Windows took the vault names, the settings file or `-ShowSecretNames` of its run back. | Nothing. |
| 0.11.21: the public repository holds the package at its root. | Nothing. |

0.11.22 closes the findings of a review of the whole tool. It has no new parameter. Nothing of it
has run on a live system yet. An unchanged command line can end differently in these places:

| What 0.11.22 does | What to do about it |
|---|---|
| A resume from a run folder which is not restricted to the current user (on a share, reached as a link, open to another account) shows the values its manifest names for the workbook, `-FromRun`, `-JsonFolder`, `-UagDeployScript`, `-OvfToolPath`, `-Browser` (a path), `-BrowserProfileDir`, `-VCenter`, `-SkipCertificateCheck`, `-AuditLog` and `-ErrorLog`, and asks once whether to take them. Only the whole word `yes` does. With no console, or with `-NoGuide`, they are not taken back, and the resume stops when it cannot do without one (the workbook, the source of an import, `-SkipCertificateCheck` of a `Deploy` or `Cycle`). Before, they came back without a word. | Keep the run folders on a local disk of the computer which runs the script. For a resume nobody watches from any other folder: give these parameters again on the command line (Step 6). |
| An export leaves the keys of `[General]` which say where vSphere creates a VM (`name`, `source`, `target`, `ds`, `folder`, `diskMode`, the networks) empty, whatever the appliance reports, with a `[warn]` when it reported one. A `Deploy` or `Cycle` row refuses an export which holds one: an appliance somebody took over could have named the vCenter Server its replacement is deployed through. | Export the appliance again. Set such a key in an override column or in an INI of your own (section 13.3). |
| Ctrl+C while a child runs in the console of the script no longer leaves the `.cfg` of Omnissa's package and an unmasked transcript behind; the row reads failed at `deploy`. | Look in vCenter for a half-made VM, then `-Resume`. |
| The console, `errors.log` and `run.log` drop control characters and escape sequences from what an appliance, a vCenter Server or a file says. | Nothing. |
| A cycle side by side whose sign-in to the old appliance fails at the cut-over no longer reads done while the old one still answers 200: the new appliance is in service, the old one was not quiesced, and both serve. An old appliance answering 503 is out of the pool, one answering nothing is taken as powered off, and the row is done (the second with a warning). | `-Resume` signs in again and finishes the cut-over (section 9.4). |
| Two rows whose `Name` cells give one file name (`uag/1` and `uag_1`) are refused in the plan. A selected row with a filled cell and a blank `Fqdn` is an error; before, one with a blank `IniFile` was left out without a word. | Rename one of the two; fill or delete the row (section 4). |
| A cycle side by side compares every address of the new appliance with every address of the old one, IPv4 and IPv6, on whatever interface. Before, it compared interface by interface. Two rows with one IPv6 address are refused as well. | Give the new appliance addresses of its own. |
| An empty state file is an error. Before, its row read as not started. State files are written whole (a temporary file, then a rename), so a stop in the middle of a write leaves the one before. | Section 13.1. |
| The waits and the durations of a run no longer change with daylight saving time. | Nothing. |
| A resume takes the workbook of its run, never the one the settings file names. `-Mode Verify -Resume` refuses another `-InService` or `-ExpectRelease` than its run had. | Leave both out of a resume, or start a new run. |
| An `Import` reports a setting the appliance held before and the file lacks as kept from before the import, and counts it as a difference, so a row which read `Imported` can now read `ImportedWithDifferences` (in a cycle, into a new appliance, it stays a note). It warns when `spEntityId` or `signAuthNRequestWithAdminCert` of the admin SAML sign-in changes. It refuses a file when neither side has any of `uagName`, `ip0` and `ip1` to compare. An import stopped during its PUT is reported as in progress, with its backup named. | Section 10. `-AllowCrossAppliance` lifts the refusal. |
| An export carries the OS compliance mode (`dsComplianceOS`) into the deployable INI, and writes `ipMode2` and the IPv6 prefix keys as the module reads them. Its warnings reach `errors.log`, one of them for advanced features switched on, which no export carries. `-SaveBaseline` keeps the baseline before when a part of the export could not be read, and names the part. `-Redact` covers secrets inside nested objects. | Save the baseline once more for an appliance deployed with the OS compliance (STIG) mode, with IPv6 addresses or with three network interfaces (section 4.5). |
| An `ipModeN` the module does not know, an IPv4 address with no `netmaskN`, an IPv6 address with no `v6ipprefixN` and a static mode with no address stop the dry run. A `[General] quiesceMode` other than `true` or `false` is a warning. | Correct the INI (section 11). |
| An `Import` stops before anything is sent when its backup could not read a part the import would overwrite. | Resume when the appliance answers (Step 4). |
| A cycle with `-ImportAfterDeploy` stops a row at its export, with nothing changed, when an authentication method or the `ssh*` settings could not be read. In place with `-AllowOverwrite`, where OVF Tool deletes the old VM, it stops for any part. | Resume: the row is exported again. |
| `-Mode Import` refuses a redacted export before anything is sent, by its run folder or by the file. | Export without `-Redact`. |
| `-SaveBaseline` never replaces the baseline of another row, and a row never takes its INI from one. | Rename one of the two rows (section 4.5). |
| On macOS and Linux the script makes `/tmp/Omnissa`, where Omnissa's package writes its settings file with passwords in clear, for the current user alone. A folder of the user's own which others could read is closed the same way; one with another owner, or a link, draws a warning; one this user cannot write into stops a `Deploy` or `Cycle` before anything is done. | Have the folder removed, or deploy from a computer nobody else signs in to (section 15.1). |
| In `results.csv` a cell starting with `=`, `+`, `-` or `@` has an apostrophe in front. | A program reading the file takes the apostrophe off, or reads `results.json`. |
| A `.csv` workbook: the line numbers of the messages count empty lines, and blanks around a header are removed. An `.xlsx` workbook without the ImportExcel module gives the error of section 13.1. | Save a `.csv` from Excel as "CSV UTF-8". |
| The guided run keeps the INI folder typed. A missing `HOME` and a log path which cannot be created give a clear message, and `-IniFolder` is ignored in a mode which reads no INI. | Nothing. |

0.11.23 names the testing of a contributor in the credits (section 16) and thanks everyone who tested
the tool. No command line behaves differently.
