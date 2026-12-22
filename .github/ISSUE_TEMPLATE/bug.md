---
name: Bug report
about: Something the script did differently from its help or its guide
title: "[bug] "
labels: bug
---

<!--
A SECURITY finding does not belong here: use GitHub private vulnerability reporting
(the Security tab, "Report a vulnerability"). See SECURITY.md.

Before posting, replace host names, addresses, user names and tenant names with
placeholders (example.test, 192.0.2.x). NEVER paste a password, a private key, a token,
a session cookie or an unmasked export.
-->

## Version and environment

- Script version (`./UAG-Automated-Deploy.ps1 -Help`, the ABOUT section):
- PowerShell version (`$PSVersionTable.PSVersion`):
- Operating system:
- UAG release of the appliances, and of the OVA for a deployment:
- Release of Omnissa's deployment package (`uagdeploy.ps1`), for Deploy and Cycle:
- vCenter release, for Deploy, Cycle and Verify:
- Sign-in of the rows: JWT (local admin) or SAML (browser):

## What was run

The mode and the command line (no password is ever on it):

```
./UAG-Automated-Deploy.ps1 -Mode ...
```

A dry run or an apply? A fresh run or `-Resume`?

## What happened

The console lines around the problem, from `console.log` of the run folder (masked already;
replace names as above):

```
```

`summary.txt` of the run folder, the section "What failed", if there is one:

```
```

## What was expected

## Anything else

The workbook row involved (with placeholder values), and the INI keys involved (names only,
values only where they are not private).
