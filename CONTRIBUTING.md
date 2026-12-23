# Contributing

Thank you for helping. This page says how the code is laid out, which rules a change keeps, and how
to run the checks a pull request must pass. By contributing, you agree your contribution is
licensed under the MIT license of this repository (`LICENSE`).

## The one rule above the others: tests stay offline

The script manages appliances in production. No test, tool or CI step may contact a Unified Access
Gateway, a Workspace ONE UEM tenant, an identity provider, a vCenter Server or OVF Tool. A wrong
password sent to a live tenant can lock a service account out.

- Every web call in a test is answered by a stub (`Invoke-RestMethod` and `Invoke-WebRequest`
  defined as functions in the test). A new test file dot-sources the offline default of
  `tests/Helpers/UagTestSupport.ps1` right after the functions of the script
  (`. $script:OfflineDefault`), so a path no stub answers fails instead of leaving the computer.
  Most of the older files define their stubs without it: do not copy such a file as the start of a
  new one.
- vCenter is the stand-in of `tests/Helpers/UagVcFolderStub.ps1`; the deployment package is the
  stand-in of `tests/fixtures/fakepkg/`.
- Names and addresses in fixtures are `example.test`, `example.com`, `192.0.2.0/24`,
  `198.51.100.0/24` and `203.0.113.0/24`. No real host name, address, tenant, account or
  certificate of any organization.
- A test with parallel workers runs `-ThrottleLimit 1` or a copy of the script with the stub in it:
  a parallel runspace starts without the stubs of the test.
- Before a pull request, run the changed test files once with the network probe:
  `$env:UAG_TEST_NET_PROBE = "$PWD/probe.txt"`; the file must stay empty (the
  `tests/UAD.Fix0104.*` files call loopback stand-ins on purpose and are left out of this run).

## Secrets never persist

No password, private key, token, keytab, PFX or API key in code, fixtures, logs, test output or
commit history. The appliance masks secrets as `*****`; keep the mask. Redaction works from an
explicit list of keys on parsed JSON, never from a regular expression over text. A new prompt
which can take a secret registers the value with the mask before anything is logged.

## The source of the script: part files

`UAG-Automated-Deploy.ps1` is ASSEMBLED and never edited by hand. Its source is the eighteen part
files under `src/parts/`, joined in a fixed order by `tools/Join-UagParts.ps1`:

```powershell
# edit a part under src/parts/, then:
pwsh -NoProfile -File tools/Join-UagParts.ps1          # writes UAG-Automated-Deploy.ps1
pwsh -NoProfile -File tools/Join-UagParts.ps1 -Check   # exit 0 when the parts and the script are equal
```

Commit the part and the assembled script together; CI runs `-Check`.

## The lifted region

`src/parts/uad-e1-lifted.ps1` holds functions copied byte for byte from the two companion tools,
`companions/Get-UAGServerCertificate.ps1` and `companions/Repair-UagIdpMetadata.ps1`, each block under
a `# Source: <file> v<version>, lines a-b` line. It is never edited by hand:

- A fix to a lifted function goes into the companion tool first (with its own version), then the
  block is copied again and its `# Source:` line updated.
- `src/parts/uad-e0-adapters.ps1` holds the blocks ADAPTED from the tools, each under
  `# Source: ..., adapted: <why>`, with every changed line marked by the version of the change.
- `pwsh -NoProfile -File tools/Compare-LiftedBlocks.ps1` proves every verbatim block identical to
  its reference and checks the citation and parameter names of every adapted block.
- The script never imports a companion tool, and the tools stay single files with no module
  dependency.

## Writing rules

- **PowerShell 7.3+** on Windows, macOS and Linux: `#Requires -Version 7.3`,
  `Set-StrictMode -Version 3.0`, `Join-Path` for paths, `$HOME` and no drive letters, no
  `powershell.exe`, no Excel COM.
- **Voice.** American English. In help text, comments, documents and reports: zero occurrences of
  the relative pronoun matched by the regular expression `t[h]at`; third person for text a customer
  reads ("the administrator"). `tools/Test-AuthoredCode.ps1` checks the authored part of the script
  (the lifted region excluded); for documents, `grep -rnwiE 't[h]at' --include='*.md' .`
- **Help.** Every `-Help` line is 78 characters or fewer; the legal disclaimer prints first.
- **Documentation of every parameter.** A new parameter gets its entry on the PARAMETERS page of
  `-Help`; `python3 tools/New-UagReadmeDocs.py` then copies the page into the parameter reference
  of the guide (`GETTING-STARTED.md`, section 14) and builds its Word and PDF forms. A new mode is
  named in the table of section 1 of the guide, a new workbook column in the guide and on the README
  sheet of `uags-template.xlsx`. `tests/UAD.Docs.Tests.ps1` fails until each is there.
- **The layout.** The root of the repository is the package a customer unzips (the script, the
  guide as Markdown and PDF, the workbook template, `README.md`, `SECURITY.md`, `LICENSE`,
  `CHANGELOG.md`, `NOT-YET-PROVEN.md`, `SHA256SUMS.txt`), beside the Word form of the guide
  (`Getting-Started.docx`, not part of a download), the tests (`tests/`), the source
  of the script (`src/parts/`), the build tools (`tools/`) and the companion tools (`companions/`).
  `.gitattributes` lets the files of the package alone into **Download ZIP** and into the source
  archives of a release; a new file a customer needs is named there and in
  `tools/New-UagPackage.ps1`. `SHA256SUMS.txt` and `.github/SHA256SUMS-source.txt`
  are written at each release.
- **Releases.** The maintainers publish a release as one commit on a branch `claude/release-<version>`.
  Once CI passes there on the three systems, `.github/workflows/release.yml` moves `main` to the commit,
  tags it, builds the zip and publishes the GitHub release. A release which changes a workflow goes
  through a pull request instead. A pull request never edits these two records by hand.
- **No invented appliance behavior.** Match the REST shapes of the published API and say in the
  code comment when a shape is not proven, with the matching line in `NOT-YET-PROVEN.md`.
- **Omnissa's package stays Omnissa's.** The script runs the stock `uagdeploy.ps1`; no part of
  Omnissa's package, OVA, documentation or appliance files is copied into this repository.
- **A changelog line** per user-visible change in `CHANGELOG.md`, and the version variable moved in
  `src/parts/uad-head.ps1` for a release.

## Running the checks

Install once:

```powershell
Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser -Force -SkipPublisherCheck
Install-Module PSScriptAnalyzer -Scope CurrentUser -Force
Install-Module ImportExcel -Scope CurrentUser -Force
```

Then, from the repository root:

```powershell
# 1. Every script parses
Get-ChildItem -Recurse -Include *.ps1, *.psm1 | ForEach-Object {
    $e = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$e)
    if ($e) { "$($_.FullName): $($e[0].Message)" } }

# 2. Parts and script agree; lifted blocks match their references
pwsh -NoProfile -File tools/Join-UagParts.ps1 -Check
pwsh -NoProfile -File tools/Compare-LiftedBlocks.ps1

# 3. Analyzer and voice on the authored part
pwsh -NoProfile -File tools/Test-AuthoredCode.ps1

# 4. The offline suite (one Pester run at a time per machine: the stand-in package
#    writes to one machine-wide folder)
Invoke-Pester -Path ./tests -Output Detailed
```

Some tests skip, by design:

- the tests reading Omnissa's deployment package from `Reference/uagdeploy-2609/` (not part of
  this repository; a contributor who downloads the package from Omnissa may place the two files
  there to run them);
- `tests/UAD.Fix0104.RealBrowser.Tests.ps1` outside Linux, or without Chrome or Chromium, Xvfb,
  python3 and openssl (it signs in through a real browser to stand-ins on loopback addresses only).

## Pull requests

Small, focused changes; a test with every fix; the template of `.github/PULL_REQUEST_TEMPLATE.md`
filled in. A security finding goes through GitHub private vulnerability reporting (`SECURITY.md`),
never a public issue or pull request.
