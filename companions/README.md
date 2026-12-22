# Companion tools

Two single-file PowerShell 7 tools by the author of `UAG-Automated-Deploy.ps1`, published here under
the MIT License of this repository (`LICENSE`). Each runs on its own; neither needs the other or the
script.

| Tool | What it does |
|---|---|
| `Get-UAGServerCertificate.ps1` | The UAG Certificate Manager: inspects, backs up, exports and rotates the certificates of an appliance, and exports its settings as JSON and as a deployable INI with side files. |
| `Repair-UagIdpMetadata.ps1` | Re-wraps an identity-provider signing certificate marked CA:TRUE as CA:FALSE over the same public key, for the admin SAML login of UAG 26.06 to 26.09.0 (UAG-14582 in Omnissa's release notes; resolved in 26.09.1). No private key is written. |

**Use `Get-UAGServerCertificate.ps1` 1.09 or later.** Every version before 1.09 follows a redirect,
with the session of the administrator and, in an update, the certificate, its private key and the
PFX password in the request. 1.09 follows none: a redirect is a failure and nothing is sent to
another address. 1.09 ran live on UAG 26.09.1: the report, the backups, the export, quiesce and
un-quiesce. Not run live yet: an update of a certificate with 1.09, a redirect from a real
appliance (tested against stand-ins), an export of an appliance with three NICs, with a static IPv6
address or in OS compliance mode, and the sign-in with the local admin.

`UAG-Automated-Deploy.ps1` carries functions of both tools, copied byte for byte into its lifted
region (`src/parts/uad-e1-lifted.ps1`) or adapted in `src/parts/uad-e0-adapters.ps1`, each under a
`# Source: <file> v<version>, lines a-b` line. `tools/Compare-LiftedBlocks.ps1` finds each tool in
this folder by its file name and proves every copied block identical. A change to a lifted function
goes into the tool first, with a new version, and the block is copied again.

Omnissa's own material (the deployment package `uagdeploy.ps1` and `uagdeploy.psm1`, the OVA, the
documentation) is not part of this repository: download it from Omnissa.
