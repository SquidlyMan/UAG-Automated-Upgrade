# Not yet proven

UAG-Automated-Deploy.ps1 has been run on test systems of its authors, from Windows and from macOS,
and not every part of it. This page lists the rest, in three tables: the readings of Omnissa's
deployment package, of OVF Tool and of the vSphere API which are not confirmed, or confirmed in
part only; the open points without an id; and the features no live run has used yet. Each entry
says what would prove it. The script, its help and its guide name an item where it matters, by the
id in the first column (for example `docs/NOT-YET-PROVEN.md, 117-1`). The page holds no host name,
address or account of any test system.

Until an item is proven, the script takes the safe side of it (a stricter check, a note, or a
refusal), and the guide marks every recipe resting on it `not yet proven in the lab`.

## Items with an id

| Id | What is assumed | What proves it |
|---|---|---|
| 90 | The time estimate of the plan for children running at once: it takes 7.5 minutes per child when two uploads overlap, against 7.0 for one alone. Two uploads at once have since taken 8 to 11 minutes each (the guide, section 9.6), so the estimate is known to be low. It shapes the printed estimate only. | More runs with two and more children at once, and a figure taken from them. |
| 113-1 | The placement discovery reads the datacenter, cluster, host, datastore, port groups and VM folder of the VM being replaced as the vSphere Client shows them. **Confirmed live**, on a vCenter answering the API of vSphere 7 and 8. Open: 6.5 to 6.7 (item 113-8). | A dry run of a Deploy row with no `target` in its INI on such a vCenter, every value of the placement block compared with the vSphere Client. |
| 113-3 | How vCenter answers `GET /vcenter/vm?names=<name>&folders=<id>`: whether `folders=` lists the VMs directly in the folder, or anywhere below it. The script is written to be right under both readings; under the second a VM below the folder blocks the name, which is stricter, never looser. | The dry run of item 117-1 with a VM of the new name in a folder below the target folder (item 117-2 shows the answer). |
| 113-6 | OVF Tool accepts the target the script builds (`vi://<user>@<vcenter>/<datacenter>/host/<cluster>`, every segment percent-encoded) and the VM folder handed over as `--vmFolder`. **Confirmed live** for a folder several levels down. Open: a folder name holding a blank or a `/`, and a datacenter inside a vCenter folder (`-DatacenterFolder`). | One deployment into such a folder, and one into such a datacenter: the new VM stands where the plan says. |
| 113-8 | vCenter 6.5 to 6.7: the older API under `/rest` (login, the `filter.` list filters, the `value` wrapper, the power calls, the folder calls) works as written. | A dry run, then one in-place cycle, on a vCenter of this generation. |
| 117-1 | **The central assumption of the folder name check.** OVF Tool's `--overwrite` replaces a VM of the name only inside the folder named by `--vmFolder` (or the top level of the datacenter), and leaves a VM of the same name in another folder alone. A VM of the new name in another folder is therefore reported as a note and kept, and the script reads it again by its id after every child. | Two throwaway VMs of one name in two folders, never the rollback of an appliance; one Deploy row of this name into a third folder; afterwards both throwaway VMs are still there with the same id and power state. Until it passes, give each new VM a name no other VM in vCenter carries. |
| 117-2 | Which way `folders=` answers (item 113-3), as the name check shows it. | The dry run of item 117-1 with one throwaway VM in a folder below the target folder: `no: <id>` in red under the reading "anywhere below", `yes (1 elsewhere)` under "directly in". |
| 1122-10 | **The words of `[General] enabledAdvancedFeatures` at a first boot.** The system settings of an appliance list the advanced features switched on, separated by commas, and the deployment package hands the INI key over as it is. Whether the first boot takes the same words is not known, so an export leaves the key empty and warns. | One deployment with the key set to the words of an appliance, and the same list read back. |
| 1116-1 | **A fresh deployment of 26.09.1 takes an IdP signing certificate marked CA:TRUE for the admin sign-in.** Omnissa's release notes of 26.09.1 list the defect as resolved (UAG-14582), and an appliance of 26.09.1 took the original metadata in place, once admin SAML was turned off and on. Since 0.11.17 the script re-wraps nothing and refuses nothing for an OVA or an appliance of 26.09.1 or later; the dry run of a Deploy or a Cycle gives one warning per row instead (one of the two items of this page where the script does not take the safe side, by decision; the other is 117-1). | One deployment of 26.09.1 from an INI whose admin IdP metadata carries the original CA:TRUE certificate: right after the first boot, before any change in the Admin UI, the admin log of the appliance registers one IdP verification certificate for admin SAML; the stored IdP certificate is the original one; an admin SAML sign-in and a SAML sign-in to an edge service both work. On a failure, `adminreset --adminSaml` on the console is the way back. |

## Items without an id

The comments of the script point at this page for these too.

| Subject | What is assumed or not known | What proves it |
|---|---|---|
| The three VM folder calls | `GET /vcenter/datacenter/{id}` (its `vm_folder`), `GET /vcenter/folder?type=VIRTUAL_MACHINE&parent_folders=<id>` and the `folders=` filter of the VM list are written from the published shape of the vSphere Automation API. They are proven live for a placement; a folder list with a result limit is not known. Every failure is a note and the row is prepared as without a folder. | Items 113-1, 113-3, 113-6 and 113-8. |
| The rename of the old VM | `Rename_Task` through the vSphere Web Services API (`POST /sdk`, header `SOAPAction: urn:vim25/6.5`) on vCenter 6.5, 6.7, 7 and 8, and the escaped form vCenter stores for `/`, `\` and `%` in a name (the script refuses these three). | One in-place cycle with `-RenameOld` on each generation. |
| An import turning admin SAML off | What the appliance does with its local admin when an imported file turns admin SAML off. | An import of such a file into a test appliance, then a local admin login. |
| The answer of the aggregate PUT | The live shape of the answer of `PUT /rest/v1/config/settings` (the script reads `hasErrorHappened` and the warning list, and decides by its own read-back). | The answer of a PUT recorded in the run folder of an import. |
| Uploaded SP metadata through the aggregate PUT | Whether the aggregate PUT stores uploaded service-provider metadata. The read-back says when it did not; the export holds the files to upload in the Admin UI. | An import of an export with uploaded SP metadata, then `GET /rest/v1/config/sp-metadata`. |
| The public chain of an interface certificate | The content type of `GET /rest/v1/config/certs/ssl/<entity>` (JSON string or text; the script takes both). | One export with the answer recorded. |
| The stats of other edge services | The node names of `/rest/v1/monitor/stats` for edge services not seen yet; a node absent from the map is still found by its identifier. | A verification of an appliance running such a service. |
| `healthCheckUrl` | The live shape of the setting, and how an appliance takes a full URL in it. The script probes the path and query of the setting on the `ip0` of each appliance, never a host the setting names. | A verification and a cut-over of an appliance whose setting holds a full URL. |
| A compliance check provider left out | What an appliance does when an edge service names a compliance check provider the prepared INI left out (a Workspace ONE Intelligence section without its credentials file). The script refuses such a row. | A first boot from such an INI on a test appliance. |
| The folder check on Windows and macOS | The check of a run folder restricted to the current user (access lists on Windows, `/bin/ls -led` on macOS) runs on the Windows and macOS runners of the CI since 0.11.20: a folder the script restricted reads as restricted, and one with another entry or mode does not. Not yet seen: a resume on an administrator's computer, on a local disk and on a share. | A resume from a run folder on each system, with and without an extra access entry. |
| An editor's own console | The VS Code PowerShell extension starts `pwsh` with `-NonInteractive` and answers `Read-Host` itself; the script treats such a host as a console. | A guided run inside the editor. |
| The Browse windows | The file and folder dialogs of the guided walk (Windows Forms on Windows, AppleScript on macOS, `zenity` on Linux) on PowerShell 7. | A guided run with `?` typed at a path question on each system. |

## Features no live run has used yet

Each is built and covered by the offline tests, and marked in the guide where it is explained. Its
first run belongs on a sacrificial appliance, with the way back at hand. What has run live, for
comparison: `Export`, `Verify`, `Import` into the same appliance, `Deploy` with the placement
discovery and with `-IntoService`, and the cycle in place with `-ImportAfterDeploy`, one row at a
time and in blocks of two in separate windows.

| Feature | Where the guide explains it | What proves it |
|---|---|---|
| The cycle side by side, the default of `-Mode Cycle`, and its cut-over by quiesce (the new appliance into service, then the old one out of the pool), `-ManualCutover` included | 9.1, 9.4, Step 5 | One such cycle on a load-balanced pair: the health URL of the new appliance answers 200, the one of the old appliance 503, and the load balancer moves the sessions. |
| `-RenameOld`: the old VM renamed before its shutdown, its name taken by the new one | 6.2, 9.8 | One in-place cycle with the switch, and one restore after a failed deployment. |
| `-DrainSeconds`: the old appliance quiesced and drained before its shutdown in place | 9.2 | One in-place cycle with the switch, and the un-quiesce of a restore. |
| The question before a hard power-off | 9.9 | An old VM whose guest does not shut down in time, answered once with yes and once with no. |
| A deployment from the INI of an export, from a baseline or a run folder (`-SaveBaseline`, `CloneFrom`) | 4.5 | One new appliance booted from such an INI, every check of its verification passed. |
| Override columns and one INI for several rows | 4.4 | One deployment of two rows from one INI. |
| An import into another appliance as disaster recovery (`-AllowCrossAppliance`), and the side objects of an import (the `ssh*` keys, the authentication methods) | 10 | Such an import into a rebuilt test appliance with its console at hand. |
| Credentials from a real SecretManagement vault (`-SecretName`, `-RootSecretName`, `-AdminSecretName`, `-AdminUserSecretName`), and the words of its errors | 7, 15.1 | One run and one resume with each. |
| The settings file and `-Pick` with the terminal grid | 3.7, 4.6 | One run with each on Windows and on macOS. |
| The passwords of extra Admin UI users (`[AdminUserN]`) | 11.3 | One deployment of such an INI, and a sign-in as the user. |
| One browser for the whole run (`-SharedBrowserProfile`, `-BrowserProfileDir`) against a real identity provider | 7.5, 15.9 | One run with two rows with `AuthMode SAML`, the second sign-in with no prompt. |
| The guided run from its first question to its end | 3.6 | One such run on each system. |
| Staying quiesced (`-StayQuiesced`), and the check of a fleet in service (`-Mode Verify -InService`) | 5, 6.8, 8 | One run with each. |
| A credential per vCenter Server (`-VCenterCredentialByHost`), and the password typed into OVF Tool (`-OvfToolPrompts`) | 7.4, 15.1 | One run with INIs naming two vCenter Servers; one deployment with the switch. |
| No placement discovery (`-NoPlacementDiscovery`), the numbered lists after a no, and an INI whose target is an ESXi host with no vCenter | 6.8, 11.1 | One deployment with each. |
| The same VM name in place, the old VM deleted (`-InPlace -AllowOverwrite`) | 6, 9.2 | One such cycle on a test appliance. |
| Linux as the computer which deploys | 2.1, 3.5 | One deployment from Linux. |
| The changes of 0.11.22 | 17 | The next live runs. |

## How to report a result

An administrator who runs one of these on a test system can report what happened through the
issues of the repository, with the item id, the release of vCenter, OVF Tool and the appliance,
and the lines of `summary.txt` (it holds no password). Leave out host names, addresses and
account names.
