<#
.SYNOPSIS
Re-wraps a CA:TRUE identity-provider signing certificate as CA:FALSE inside
SAML IdP metadata so Unified Access Gateway 26.06 to 26.09.0 accept it for
admin SAML (resolved in 26.09.1, UAG-14582).

.DESCRIPTION
On UAG 26.06 to 26.09.0 (resolved in 26.09.1, UAG-14582) the admin SAML
relying-party provider keeps an IdP certificate only when its Basic
Constraints extension is absent or reads CA:FALSE. A self-signed CA:TRUE
signing certificate, which is what Workspace ONE Access publishes, is dropped
silently: admin.log reports "Registering 0 IDP verification certificate(s)"
and every admin SAML login fails with "Invalid credentials".

The script reads the IdP metadata, locates every X509Certificate element,
and for each certificate marked CA:TRUE issues a replacement carrying the
SAME public key with Basic Constraints CA:FALSE and Key Usage
digitalSignature, signed by a throwaway RSA key created in memory and
discarded at once. Every copy of the original value is replaced; every other
byte of the document, the entity ID and the endpoints included, is kept. The
public key is compared before and after, the result is parsed as XML, and
only then is it written. Certificates already marked CA:FALSE, or with no
Basic Constraints extension, are left alone, as is any certificate inside an
XML Signature block.

Nothing secret is read or written. The IdP's private key is never involved.

The re-wrap is an interim measure for UAG 26.06 to 26.09.0. Many identity
providers publish a self-signed signing certificate (Basic Constraints
CA:TRUE), and the same certificate signs the assertions for every service
provider federated with the IdP, so replacing it is a coordinated change
across all of them. With the re-wrap nothing changes on the IdP or on any
other service provider. UAG 26.09.1 accepts the original certificate again
(UAG-14582): upgrade when you can, upload the metadata as the IdP publishes
it, turn admin SAML off and on again so the appliance reloads it, confirm
the admin SAML login from a second browser while the first session stays
open, and retire the re-wrapped file.

.PARAMETER MetadataPath
Path to the IdP metadata XML as downloaded from the identity provider.
Prompted for when omitted on an interactive run.

.PARAMETER OutputPath
Where to write the re-wrapped metadata: a file path, or a folder (the file
is then named <input stem>-rewrapped.xml). Default: next to the input with
the same generated name. Never the input file itself.

.PARAMETER ValidityYears
Validity of each re-wrapped certificate in years (1-30, default 10). Choose
a span beyond the IdP certificate's own expiry.

.PARAMETER Subject
Subject of the re-wrapped certificate in RFC 2253 order (CN first), for
example "CN=My IdP (re-wrapped CA:FALSE), O=Example". Default: the original
subject with " (re-wrapped CA:FALSE)" appended to its CN, in the original's
own attribute order. Informational only.

.PARAMETER ReportOnly
Inspect and report; write nothing. Exit code 0 when no certificate needs
re-wrapping, 2 when at least one does.

.PARAMETER Force
Overwrite an existing output file.

.PARAMETER PassThru
Also emit one object per certificate site to the pipeline.

.PARAMETER AuditLog
Append-only audit log: a file path or a folder (default file name
Repair-UagIdpMetadata-audit.log). One line per run, on every exit path.

.PARAMETER ErrorLog
Error log: a file path or a folder (default file name
Repair-UagIdpMetadata-errors.log). Written only when something fails.

.PARAMETER Help
Show the formatted help and exit.

.EXAMPLE
./Repair-UagIdpMetadata.ps1 -MetadataPath ./idp.xml
Writes ./idp-rewrapped.xml when the signing certificate is CA:TRUE.

.EXAMPLE
./Repair-UagIdpMetadata.ps1 -MetadataPath ./idp.xml -ReportOnly
Reports every certificate and exits 2 when a re-wrap is needed.

.NOTES
Author  : Dean Flaming
Version : 1.04 (2026-12-21)
Changes : 1.02 to 1.04 texts only: release range, return to the original
Fixed in: UAG-14582 (Omnissa UAG 26.09.1 release notes, resolved)
#>
#Requires -Version 7.2
[CmdletBinding()]
param(
    [string] $MetadataPath,
    [string] $OutputPath,
    [ValidateRange(1, 30)]
    [int]    $ValidityYears = 10,
    [string] $Subject,
    [switch] $ReportOnly,
    [switch] $Force,
    [switch] $PassThru,
    [string] $AuditLog,
    [string] $ErrorLog,
    [Alias('h')]
    [switch] $Help
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$script:Version      = '1.04'
$script:ScriptName   = $MyInvocation.MyCommand.Name
$script:RunStarted   = Get-Date
$script:AuditPath    = $null
$script:AuditWritten = $false
$script:ErrorPath    = $null
$script:UiWidth      = 78
$script:Marker       = ' (re-wrapped CA:FALSE)'
$script:IssuerDn     = 'CN=throwaway signer for re-wrapped IdP key'
$script:ExitCode     = 1
$script:Stopped      = $false

# ---------------------------------------------------------------------------
# Presentation (house standard: color only on an interactive terminal)
# ---------------------------------------------------------------------------

function Initialize-UiStyle {
    $useColor = $true
    if ($env:NO_COLOR) { $useColor = $false }
    try { if ([Console]::IsOutputRedirected) { $useColor = $false } } catch { }
    if ($env:OMNISSA_UI_COLOR) { $useColor = $true }

    $e = [char]27
    if ($useColor) {
        $script:ui = @{
            Reset   = "$e[0m"
            Banner  = "$e[1;97;44m"
            Section = "$e[1;96;100m"
            Legal   = "$e[1;97;41m"
            Rule    = "$e[38;5;240m"
            Cmd     = "$e[92m"
            Flag    = "$e[1;93m"
            Text    = "$e[38;5;250m"
            Warn    = "$e[1;91m"
            Notice  = "$e[1;93m"
            Ok      = "$e[92m"
            Info    = "$e[96m"
            Url     = "$e[4;94m"
            Dim     = "$e[38;5;244m"
        }
    } else {
        $script:ui = @{}
        foreach ($k in 'Reset','Banner','Section','Legal','Rule','Cmd','Flag',
                       'Text','Warn','Notice','Ok','Info','Url','Dim') { $script:ui[$k] = '' }
    }
}

function Get-WrappedLines {
    param([string]$Text, [int]$Width = 78, [string]$Indent = '')
    $out = [System.Collections.Generic.List[string]]::new(); $cur = ''
    foreach ($w in ($Text -split '\s+' | Where-Object { $_ })) {
        $cand = if ($cur) { "$cur $w" } else { "$Indent$w" }
        if ($cand.Length -le $Width) { $cur = $cand }
        else { if ($cur) { $out.Add($cur) }; $cur = "$Indent$w" }
    }
    if ($cur) { $out.Add($cur) }
    return $out
}

function Write-UiRule { Write-Host ($script:ui.Rule + ('-' * $script:UiWidth) + $script:ui.Reset) }

function Write-UiSection {
    param([string]$Text, [switch]$Legal)
    Write-Host ''
    $tag = if ($Legal) { $script:ui.Legal } else { $script:ui.Section }
    Write-Host ($tag + ' ' + $Text + ' ' + $script:ui.Reset)
    Write-UiRule
}

function Write-UiText { param([string]$T, [string]$I = '  ')
    foreach ($l in (Get-WrappedLines -Text $T -Width $script:UiWidth -Indent $I)) {
        Write-Host ($script:ui.Text + $l + $script:ui.Reset) } }

function Write-UiWarn { param([string]$T, [string]$I = '  ')
    foreach ($l in (Get-WrappedLines -Text $T -Width $script:UiWidth -Indent $I)) {
        Write-Host ($script:ui.Warn + $l + $script:ui.Reset) } }

function Write-UiNote { param([string]$T, [string]$I = '  ')
    foreach ($l in (Get-WrappedLines -Text $T -Width $script:UiWidth -Indent $I)) {
        Write-Host ($script:ui.Notice + $l + $script:ui.Reset) } }

function Write-UiOk { param([string]$T, [string]$I = '  ')
    foreach ($l in (Get-WrappedLines -Text $T -Width $script:UiWidth -Indent $I)) {
        Write-Host ($script:ui.Ok + $l + $script:ui.Reset) } }

function Write-UiInfo { param([string]$T, [string]$I = '  ')
    foreach ($l in (Get-WrappedLines -Text $T -Width $script:UiWidth -Indent $I)) {
        Write-Host ($script:ui.Info + $l + $script:ui.Reset) } }

function Write-UiLine    { param([string]$T) Write-Host ($script:ui.Text + '  ' + $T + $script:ui.Reset) }   # no wrap: paths, hashes
function Write-UiOkLine  { param([string]$T) Write-Host ($script:ui.Ok + '  ' + $T + $script:ui.Reset) }
function Write-UiCaption { param([string]$T) Write-Host ($script:ui.Dim + '  ' + $T + $script:ui.Reset) }
function Write-UiCmd     { param([string]$T) Write-Host ($script:ui.Cmd + '  ' + $T + $script:ui.Reset) }

function Write-UiParam {
    param([string]$Flag, [string]$Desc)
    $col = 22
    $lines = @(Get-WrappedLines -Text $Desc -Width ($script:UiWidth - $col))
    $pad = "  $Flag".PadRight($col)
    $first = $true
    foreach ($l in $lines) {
        if ($first) { Write-Host ($script:ui.Flag + $pad + $script:ui.Reset + $script:ui.Text + $l + $script:ui.Reset); $first = $false }
        else        { Write-Host ($script:ui.Text + (' ' * $col) + $l + $script:ui.Reset) }
    }
}

function Show-LaunchNotice {
    Write-Host ''
    Write-Host ($script:ui.Notice +
      '  UNSUPPORTED - provided "AS IS", NO WARRANTY. Use at your own risk. Neither' + $script:ui.Reset)
    Write-Host ($script:ui.Notice +
      '  Omnissa nor the author is liable for any damages. Full text: -Help' + $script:ui.Reset)
    Write-Host ''
}

function Show-Disclaimer {
    Write-UiSection 'LEGAL DISCLAIMER - UNSUPPORTED, USE AT YOUR OWN RISK' -Legal
    Write-UiWarn ('This script is an UNSUPPORTED utility. It is NOT an Omnissa product ' +
        'or offering, and it is not covered by any Omnissa support, maintenance, or ' +
        'service-level agreement.')
    Write-UiWarn ('It is provided "AS IS" and "AS AVAILABLE", WITHOUT WARRANTY OF ANY ' +
        'KIND, express or implied, including but not limited to the implied warranties ' +
        'of merchantability, fitness for a particular purpose, title, and non-infringement.')
    Write-UiWarn ('YOU USE IT ENTIRELY AT YOUR OWN RISK. You are solely responsible for ' +
        'validating its behavior, for the metadata you feed it, and for any effect it ' +
        'has on your environment or data.')
    Write-UiWarn ('TO THE MAXIMUM EXTENT PERMITTED BY LAW, NEITHER OMNISSA NOR THE ' +
        'AUTHOR SHALL BE LIABLE FOR ANY CLAIM, LOSS, OR DAMAGES WHATSOEVER - direct, ' +
        'indirect, incidental, special, exemplary, or consequential (including loss of ' +
        'data, revenue, or profits) - arising from or in connection with the use of, or ' +
        'inability to use, this script.')
    Write-UiWarn ('Use of Omnissa products is governed by your agreement with Omnissa; ' +
        'customers assume all responsibility for changes made to their configuration.')
}

function Show-Help {
    Write-Host ($script:ui.Banner + ('  Repair-UagIdpMetadata.ps1  v' + $script:Version +
        '  -  CA:FALSE re-wrap for UAG admin SAML  ').PadRight($script:UiWidth) + $script:ui.Reset)
    Show-Disclaimer

    Write-UiSection 'SYNOPSIS'
    Write-UiText ('Re-wraps a CA:TRUE identity-provider signing certificate as CA:FALSE ' +
        'inside SAML IdP metadata so Unified Access Gateway 26.06 to 26.09.0 accept ' +
        'it for admin SAML (resolved in 26.09.1, UAG-14582). Reads one XML file, ' +
        'writes one XML file, touches nothing else.')

    Write-UiSection 'DESCRIPTION'
    Write-UiText ('On UAG 26.06 to 26.09.0 the admin SAML relying-party provider keeps an IdP ' +
        'certificate only when its Basic Constraints extension is absent or reads ' +
        'CA:FALSE. A self-signed CA:TRUE signing certificate, which is what Workspace ' +
        'ONE Access publishes, is dropped silently: admin.log reports "Registering 0 ' +
        'IDP verification certificate(s)" and every admin SAML login fails with ' +
        '"Invalid credentials". Resolved in 26.09.1 (UAG-14582): from ' +
        'there on, use the metadata as the IdP publishes it.')
    Write-Host ''
    Write-UiText ('The script locates every X509Certificate element in the metadata. ' +
        'For each certificate marked CA:TRUE it issues a replacement carrying the ' +
        'SAME public key with Basic Constraints CA:FALSE and Key Usage ' +
        'digitalSignature, signed by a throwaway RSA key created in memory and ' +
        'discarded at once. Every copy of the original value is replaced; every ' +
        'other byte of the document, the entity ID and the endpoints included, is ' +
        'kept. The public key is compared before and after, the result is parsed as ' +
        'XML, and only then is it written. Certificates already CA:FALSE, or with no ' +
        'Basic Constraints extension, and certificates inside an XML Signature block ' +
        'are left alone.')
    Write-Host ''
    Write-UiText ('The re-wrap is an interim measure for UAG 26.06 to 26.09.0. Many identity ' +
        'providers publish a self-signed signing certificate (Basic Constraints ' +
        'CA:TRUE), and the same certificate signs the assertions for every service ' +
        'provider federated with the IdP, so replacing it is a coordinated change ' +
        'across all of them. With the re-wrap nothing changes on the IdP or on any ' +
        'other service provider. UAG 26.09.1 accepts the original certificate again ' +
        '(UAG-14582): upgrade when you can, upload the metadata as the IdP publishes ' +
        'it, turn admin SAML off and on again so the appliance reloads it, confirm ' +
        'the admin SAML login from a second browser while the first session stays ' +
        'open, and retire the re-wrapped file.')
    Write-Host ''
    Write-UiText ('Verified in the lab with Workspace ONE Access through the Admin UI ' +
        'upload and through an unattended PowerShell deployment. Rebuild the file ' +
        'whenever the IdP rotates its signing key.')

    Write-UiSection 'PARAMETERS'
    Write-UiParam '-MetadataPath <file>' ('The IdP metadata XML as downloaded from the ' +
        'identity provider. Prompted for when omitted on an interactive run.')
    Write-UiParam '-OutputPath <path>' ('File path, or a folder (then <input ' +
        'stem>-rewrapped.xml inside it). Default: next to the input with the same ' +
        'generated name. Never the input file itself.')
    Write-UiParam '-ValidityYears <n>' ('Validity of each re-wrapped certificate, 1-30 ' +
        'years (default 10). Choose a span beyond the IdP certificate''s own expiry.')
    Write-UiParam '-Subject <X.500>' ('Subject of the re-wrapped certificate in RFC 2253 ' +
        'order (CN first), for example "CN=My IdP (re-wrapped CA:FALSE), O=Example". ' +
        'Default: the original subject with " (re-wrapped CA:FALSE)" appended to ' +
        'its CN, in the original''s own attribute order. Informational only.')
    Write-UiParam '-ReportOnly' ('Inspect and report, write nothing. Exit 0 = acceptable ' +
        'as published, exit 2 = at least one certificate needs re-wrapping.')
    Write-UiParam '-Force' 'Overwrite an existing output file.'
    Write-UiParam '-PassThru' 'Also emit one object per certificate site to the pipeline.'
    Write-UiParam '-AuditLog <path>' ('Append-only audit log, file or folder (default name ' +
        'Repair-UagIdpMetadata-audit.log). One line per run, on every exit path.')
    Write-UiParam '-ErrorLog <path>' ('Error log, file or folder (default name ' +
        'Repair-UagIdpMetadata-errors.log). Written only when something fails.')
    Write-UiParam '-Help' 'This text.'

    Write-UiSection 'EXAMPLES'
    Write-UiCaption '# Prompted run - asks for the metadata path'
    Write-UiCmd './Repair-UagIdpMetadata.ps1'
    Write-Host ''
    Write-UiCaption '# Inspect only: exit 0 = acceptable as published, exit 2 = re-wrap needed'
    Write-UiCmd './Repair-UagIdpMetadata.ps1 -MetadataPath ./idp.xml -ReportOnly'
    Write-Host ''
    Write-UiCaption '# Re-wrap into the default file next to the input (./idp-rewrapped.xml)'
    Write-UiCmd './Repair-UagIdpMetadata.ps1 -MetadataPath ./idp.xml'
    Write-Host ''
    Write-UiCaption '# Unattended, every switch, with audit and error logs'
    Write-UiCmd './Repair-UagIdpMetadata.ps1 -MetadataPath ./idp.xml `'
    Write-UiCmd '    -OutputPath ./out/idp-rewrapped.xml -ValidityYears 10 -Force `'
    Write-UiCmd '    -AuditLog ./logs/ -ErrorLog ./logs/'
    Write-Host ''
    Write-UiCaption '# Pipeline: list the certificate sites needing a re-wrap'
    Write-UiCmd './Repair-UagIdpMetadata.ps1 -MetadataPath ./idp.xml -ReportOnly -PassThru |'
    Write-UiCmd '    Where-Object Action -eq ''re-wrap'' | Format-Table Site, Use, Subject'
    Write-Host ''
    Write-UiCaption '# Deploy: point the PowerShell deployment INI at the result'
    Write-UiCmd '[IDPExternalMetadata1]'
    Write-UiCmd 'metadataXmlFile=/path/to/idp-rewrapped.xml'
    Write-Host ''
    Write-UiCaption '# Verify on the appliance after the upload or the deploy'
    Write-UiCmd 'grep ''IDP verification certificate'' /opt/omnissa/gateway/logs/admin.log'

    Write-UiSection 'OUTPUT'
    Write-UiText ('Console: one line per certificate site (KeyDescriptor use, Basic ' +
        'Constraints, action, subject), then for each re-wrapped certificate its new ' +
        'subject, issuer, expiry, SHA-256 thumbprint and the unchanged public-key ' +
        'hash, then the output path with its size and SHA-256.')
    Write-UiText ('File: the input document with only the certificate values replaced. ' +
        'Encoding, byte-order mark and line endings follow the input.')
    Write-UiText ('-PassThru objects: Site, Use, Subject, BasicConstraints, Action ' +
        '(re-wrap | keep | skip), OriginalThumbprint and NewThumbprint (SHA-256), ' +
        'PublicKeySha256, OutputPath.')

    Write-UiSection 'LOGGING'
    Write-UiText ('-AuditLog appends one key=value line per run (time, user, host, ' +
        'script, version, outcome, stage, rows = certificate values replaced, ' +
        'durationSec, detail) and writes its header comment once. -ErrorLog appends ' +
        'the failure with line number, statement and stack trace. Neither log ever ' +
        'holds a secret: the script handles public material only.')

    Write-UiSection 'EXIT CODES'
    Write-UiText '0  success, or nothing to re-wrap (the document is acceptable as published)'
    Write-UiText '1  failure: missing or unreadable input, malformed XML, no certificate'
    Write-UiText '   element, key mismatch after the re-wrap, output exists without -Force'
    Write-UiText '2  -ReportOnly found at least one CA:TRUE certificate (re-wrap needed)'

    Write-UiSection 'REQUIREMENTS'
    Write-UiText ('PowerShell 7.2 or later (pwsh) on Windows, macOS or Linux; the Windows ' +
        'PowerShell 5.1 shipped with Windows is not enough. No OpenSSL, no module, no ' +
        'network, no credentials. Read access to the metadata file and write access ' +
        'to the output folder.')

    Write-UiSection 'ABOUT'
    Write-UiText ('Author: Dean Flaming. Version ' + $script:Version + ', created 2026-11-03, ' +
        'updated 2026-12-21. An interim measure for UAG 26.06 to 26.09.0; ' +
        'UAG 26.09.1 resolves the defect (UAG-14582).')

    Write-UiSection 'REFERENCES'
    Write-UiText 'Omnissa Unified Access Gateway 26.09.1 release notes, Resolved Issues:'
    Write-UiText 'UAG-14582'
    Write-Host ''
}

# ---------------------------------------------------------------------------
# Logs (house standard: append only, one audit line per run on every exit path)
# ---------------------------------------------------------------------------

function Resolve-LogPath {
    param([string]$Value, [string]$DefaultName)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    $v = $Value.Trim()
    if ((Test-Path -LiteralPath $v -PathType Container) -or
        $v.EndsWith([IO.Path]::DirectorySeparatorChar) -or $v.EndsWith('/')) {
        $v = Join-Path $v $DefaultName
    }
    $dir = Split-Path -Parent $v
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    return $v
}

function Write-AuditEntry {
    param([Parameter(Mandatory)][ValidateSet('SUCCESS','FAILED')][string]$Outcome,
          [string]$Stage, [int]$Rows = -1, [string]$Detail)
    if (-not $script:AuditPath -or $script:AuditWritten) { return }
    $fields = [ordered]@{
        time    = (Get-Date).ToString('o')
        user    = [Environment]::UserName
        host    = [Environment]::MachineName
        script  = $script:ScriptName
        version = $script:Version
        outcome = $Outcome
    }
    if ($Stage)      { $fields['stage'] = $Stage }
    if ($Rows -ge 0) { $fields['rows']  = $Rows }
    $fields['durationSec'] = [math]::Round(((Get-Date) - $script:RunStarted).TotalSeconds, 1)
    if ($Detail) { $fields['detail'] = ($Detail -replace '\s+', ' ').Trim() }

    $line = ($fields.GetEnumerator() | ForEach-Object {
        $v = [string]$_.Value
        if ($v -match '[\s"]') { '{0}="{1}"' -f $_.Key, ($v -replace '"', "'") } else { '{0}={1}' -f $_.Key, $v }
    }) -join ' '

    if (-not (Test-Path -LiteralPath $script:AuditPath)) {
        Add-Content -LiteralPath $script:AuditPath -Encoding utf8 `
            -Value ('# {0} audit log - append only - created {1}' -f $script:ScriptName, (Get-Date).ToString('o'))
    }
    Add-Content -LiteralPath $script:AuditPath -Value $line -Encoding utf8
    $script:AuditWritten = $true
}

function Write-ErrorEntry {
    param([Parameter(Mandatory)][string]$Message, [string]$Stage,
          [System.Management.Automation.ErrorRecord]$Record)
    Write-UiWarn $Message
    if (-not $script:ErrorPath) { return }
    $stamp = (Get-Date).ToString('o')
    $lines = @("$stamp [ERROR]$(if ($Stage) { " [$Stage]" }) $Message")
    if ($Record) {
        $lines += "$stamp [ERROR]   at $($Record.InvocationInfo.ScriptLineNumber): $($Record.InvocationInfo.Line.Trim())"
        if ($Record.Exception.StackTrace) {
            $lines += ($Record.Exception.StackTrace -split "`n" | ForEach-Object { "$stamp [TRACE]   $_" })
        }
    }
    if (-not (Test-Path -LiteralPath $script:ErrorPath)) {
        Add-Content -LiteralPath $script:ErrorPath -Encoding utf8 `
            -Value ('# {0} error log - created {1}' -f $script:ScriptName, $stamp)
    }
    Add-Content -LiteralPath $script:ErrorPath -Value $lines -Encoding utf8
}

function Stop-Run {
    # Logs the failure (console, error log, audit) and ends the run with exit 1.
    param([string]$Message, [string]$Stage, [System.Management.Automation.ErrorRecord]$Record)
    Write-ErrorEntry -Message $Message -Stage $Stage -Record $Record
    Write-AuditEntry -Outcome FAILED -Stage $Stage -Detail $Message
    $script:Stopped  = $true
    $script:ExitCode = 1
    throw 'STOP'
}

# ---------------------------------------------------------------------------
# Document handling
# ---------------------------------------------------------------------------

function Read-TextDocument {
    # Reads the file as text, remembering the encoding and byte-order mark so the
    # output can be written the same way. UTF-8 (with or without BOM) and UTF-16.
    param([string]$Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    $skip = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $enc = [Text.UTF8Encoding]::new($true, $true); $skip = 3; $name = 'UTF-8 with BOM'
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $enc = [Text.UnicodeEncoding]::new($false, $true, $true); $skip = 2; $name = 'UTF-16 LE'
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        $enc = [Text.UnicodeEncoding]::new($true, $true, $true); $skip = 2; $name = 'UTF-16 BE'
    } else {
        $enc = [Text.UTF8Encoding]::new($false, $true); $name = 'UTF-8'
    }
    $text = $enc.GetString($bytes, $skip, $bytes.Length - $skip)
    $newline = if ($text -match "`r`n") { 'CRLF line endings' } elseif ($text -match "`n") { 'LF line endings' } else { 'single line, no line endings' }
    return [pscustomobject]@{ Text = $text; Encoding = $enc; EncodingName = $name; Newline = $newline; Bytes = $bytes.Length }
}

function ConvertTo-XmlDocument {
    # Strict, DTD-free parse: proves the text is well-formed XML.
    param([string]$Text)
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $reader = [Xml.XmlReader]::Create([IO.StringReader]::new($Text), $settings)
    try {
        $doc = [Xml.XmlDocument]::new()
        $doc.Load($reader)
        return $doc
    } finally { $reader.Dispose() }
}

function Get-CertificateSites {
    # Every X509Certificate element (any namespace prefix) with its position, the
    # enclosing KeyDescriptor's use attribute and whether it sits inside an XML
    # Signature block. Positions are text offsets, so the replacement can splice
    # the new value in without re-serializing the document.
    param([string]$Text)
    $rx       = [regex]'<(?:[\w.\-]+:)?X509Certificate\b[^>]*>(?<val>[^<]*)</(?:[\w.\-]+:)?X509Certificate\s*>'
    $kdOpen   = [regex]'<(?:[\w.\-]+:)?KeyDescriptor\b([^>]*)>'
    $kdClose  = [regex]'</(?:[\w.\-]+:)?KeyDescriptor\s*>'
    $sigOpen  = [regex]'<(?:[\w.\-]+:)?Signature\b[^>]*>'
    $sigClose = [regex]'</(?:[\w.\-]+:)?Signature\s*>'
    $sites = [System.Collections.Generic.List[object]]::new()
    $n = 0
    foreach ($m in $rx.Matches($Text)) {
        $n++
        $before = $Text.Substring(0, $m.Index)
        $use = 'none'
        $lastOpen  = $kdOpen.Matches($before)  | Select-Object -Last 1
        $lastClose = $kdClose.Matches($before) | Select-Object -Last 1
        if ($lastOpen -and (-not $lastClose -or $lastClose.Index -lt $lastOpen.Index)) {
            $use = if ($lastOpen.Groups[1].Value -match 'use\s*=\s*"([^"]*)"') { $Matches[1] } else { 'unspecified' }
        }
        $sOpen  = $sigOpen.Matches($before)  | Select-Object -Last 1
        $sClose = $sigClose.Matches($before) | Select-Object -Last 1
        $inSig  = [bool]($sOpen -and (-not $sClose -or $sClose.Index -lt $sOpen.Index))
        $val = $m.Groups['val']
        $sites.Add([pscustomobject]@{
            Site        = $n
            ValueIndex  = $val.Index
            ValueLength = $val.Length
            Normalized  = ($val.Value -replace '\s', '')
            Use         = $use
            InSignature = $inSig
        })
    }
    return ,$sites
}

function ConvertTo-X509 {
    param([byte[]]$Der)
    $loader = 'System.Security.Cryptography.X509Certificates.X509CertificateLoader' -as [type]
    if ($loader) { return $loader::LoadCertificate($Der) }
    return [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($Der)
}

function Get-BasicConstraintState {
    # 'CA:TRUE', 'CA:FALSE' or 'absent'. Java's getBasicConstraints() returns a
    # negative value for the last two, so only 'CA:TRUE' is dropped by the UAG.
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert)
    $ext = $Cert.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' } | Select-Object -First 1
    if ($null -eq $ext) { return 'absent' }
    $bc = if ($ext -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]) { $ext }
          else { [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($ext, $ext.Critical) }
    if ($bc.CertificateAuthority) { return 'CA:TRUE' } else { return 'CA:FALSE' }
}

function Get-SpkiHash {
    # SHA-256 of the SubjectPublicKeyInfo: the identity of the key itself.
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert)
    $spki = $Cert.PublicKey.ExportSubjectPublicKeyInfo()
    return [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($spki))
}

function Get-CertSha256 {
    # SHA-256 thumbprint of the whole certificate (.NET's Thumbprint property is SHA-1).
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert)
    return [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Cert.RawData))
}

function Get-DefaultSubject {
    # The original subject with the marker appended to its CN; falls back to a
    # bare CN when the original has no CN or does not round-trip.
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert)
    $orig = $Cert.Subject
    $candidate = $null
    if ($orig -match '(^|, )CN=') {
        $candidate = $orig -replace '(^|, )CN=([^,]+)', ('$1CN=$2' + $script:Marker)
    }
    if ($candidate) {
        try { $null = [System.Security.Cryptography.X509Certificates.X500DistinguishedName]::new($candidate); return $candidate } catch { }
    }
    $cn = $Cert.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
    if ([string]::IsNullOrWhiteSpace($cn)) { $cn = 'IdP signing key' }
    return ('CN=' + ($cn -replace '[,+="<>;\\]', ' ') + $script:Marker)
}

function New-LeafWrappedCertificate {
    # A new certificate over the SAME public key, Basic Constraints CA:FALSE and
    # Key Usage digitalSignature (both critical), issued by a throwaway RSA key
    # which lives only inside this function.
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert,
          [string]$SubjectDn, [int]$Years, [string]$IssuerDn)
    $subject = [System.Security.Cryptography.X509Certificates.X500DistinguishedName]::new($SubjectDn)
    $issuer  = [System.Security.Cryptography.X509Certificates.X500DistinguishedName]::new($IssuerDn)
    $sha256  = [System.Security.Cryptography.HashAlgorithmName]::SHA256
    $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($Cert)
    if ($rsa) {
        $req = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new(
            $subject, $rsa, $sha256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    } else {
        $ec = [System.Security.Cryptography.X509Certificates.ECDsaCertificateExtensions]::GetECDsaPublicKey($Cert)
        if (-not $ec) { throw ("unsupported public key type '" + $Cert.PublicKey.Oid.FriendlyName + "' (RSA and ECDSA are supported)") }
        $req = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new($subject, $ec, $sha256)
    }
    $req.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($false, $false, 0, $true))
    $req.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new(
            [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature, $true))
    $req.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509SubjectKeyIdentifierExtension]::new($req.PublicKey, $false))

    $signer = [System.Security.Cryptography.RSA]::Create(2048)
    try {
        $gen = [System.Security.Cryptography.X509Certificates.X509SignatureGenerator]::CreateForRSA(
            $signer, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $serial = [System.Security.Cryptography.RandomNumberGenerator]::GetBytes(16)
        $serial[0] = [byte](($serial[0] -band 0x3F) -bor 0x40)   # positive, never zero
        $notBefore = [DateTimeOffset]::UtcNow.AddMinutes(-5)
        $notAfter  = $notBefore.AddYears($Years)
        return $req.Create($issuer, $gen, $notBefore, $notAfter, $serial)
    } finally {
        $signer.Dispose()   # the throwaway private key ends here
    }
}

function Get-ActionColor {
    param([string]$Action)
    switch ($Action) {
        're-wrap' { return $script:ui.Flag }
        'keep'    { return $script:ui.Ok }
        default   { return $script:ui.Dim }
    }
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

function Invoke-Main {
    # -- input ---------------------------------------------------------------
    $path = $MetadataPath
    if ([string]::IsNullOrWhiteSpace($path)) {
        if (-not [Console]::IsInputRedirected) {
            $path = "$(Read-Host 'Path to the IdP metadata XML')".Trim()
        }
        if ([string]::IsNullOrWhiteSpace($path)) {
            Stop-Run -Message '-MetadataPath is required: the IdP metadata XML to inspect.' -Stage 'Input'
        }
    }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        Stop-Run -Message ("Metadata file not found: " + $path) -Stage 'Input'
    }
    $inPath = (Resolve-Path -LiteralPath $path).Path

    $doc = $null
    try { $doc = Read-TextDocument -Path $inPath }
    catch { Stop-Run -Message ("Cannot read the metadata as text (" + $_.Exception.Message + "): " + $inPath) -Stage 'Input' -Record $_ }

    $inXml = $null
    try { $inXml = ConvertTo-XmlDocument -Text $doc.Text }
    catch { Stop-Run -Message ("The metadata is not well-formed XML (" + $_.Exception.Message + "): " + $inPath) -Stage 'Input' -Record $_ }
    $entityId = $inXml.DocumentElement.GetAttribute('entityID')
    $inCertElements = $inXml.GetElementsByTagName('X509Certificate', 'http://www.w3.org/2000/09/xmldsig#').Count

    Write-UiSection 'INPUT'
    Write-UiLine ('File      : ' + $inPath)
    Write-UiLine ('Encoding  : ' + $doc.EncodingName + ', ' + $doc.Newline + ', ' + $doc.Bytes + ' bytes')
    Write-UiLine ('Root      : ' + $inXml.DocumentElement.Name + $(if ($entityId) { '  entityID=' + $entityId } else { '  (no entityID attribute)' }))

    $sites = Get-CertificateSites -Text $doc.Text
    if ($sites.Count -eq 0) {
        Stop-Run -Message 'No X509Certificate element found in the document; nothing to inspect.' -Stage 'Inspect'
    }
    if ($doc.Text -match '<(?:[\w.\-]+:)?Signature\b') {
        Write-UiNote ('[note] The document carries an XML Signature. Editing a certificate value ' +
            'invalidates it; certificates inside the Signature block are left untouched, and ' +
            'the UAG''s handling of a signed document after this edit is untested.')
    }

    # -- inspect -------------------------------------------------------------
    $certs = @{}   # normalized base64 -> info
    foreach ($s in $sites) {
        if ($s.InSignature) {
            $s | Add-Member -NotePropertyName Action -NotePropertyValue 'skip'
            $s | Add-Member -NotePropertyName Subject -NotePropertyValue '(inside the XML Signature block)'
            $s | Add-Member -NotePropertyName BasicConstraints -NotePropertyValue '-'
            $s | Add-Member -NotePropertyName OriginalThumbprint -NotePropertyValue ''
            continue
        }
        if (-not $certs.ContainsKey($s.Normalized)) {
            $cert = $null
            try { $cert = ConvertTo-X509 -Der ([Convert]::FromBase64String($s.Normalized)) }
            catch { Stop-Run -Message ("Certificate site " + $s.Site + " does not decode as an X.509 certificate (" + $_.Exception.Message + ").") -Stage 'Inspect' -Record $_ }
            $state = Get-BasicConstraintState -Cert $cert
            $certs[$s.Normalized] = [pscustomobject]@{
                Cert   = $cert
                State  = $state
                Spki   = Get-SpkiHash -Cert $cert
                Action = if ($state -eq 'CA:TRUE') { 're-wrap' } else { 'keep' }
                New    = $null
                NewB64 = $null
            }
        }
        $info = $certs[$s.Normalized]
        $s | Add-Member -NotePropertyName Action -NotePropertyValue $info.Action
        $s | Add-Member -NotePropertyName Subject -NotePropertyValue $info.Cert.Subject
        $s | Add-Member -NotePropertyName BasicConstraints -NotePropertyValue $info.State
        $s | Add-Member -NotePropertyName OriginalThumbprint -NotePropertyValue (Get-CertSha256 -Cert $info.Cert)
    }

    Write-UiSection 'CERTIFICATES'
    Write-Host ($script:ui.Dim + ('{0,2}  {1,-12} {2,-9} {3,-7}  {4}' -f '#', 'KeyDescr.', 'BasicCon', 'Action', 'Subject') + $script:ui.Reset)
    foreach ($s in $sites) {
        $subj = [string]$s.Subject
        if ($subj.Length -gt 42) { $subj = $subj.Substring(0, 39) + '...' }
        $line = '{0,2}  {1,-12} {2,-9} ' -f $s.Site, $s.Use, $s.BasicConstraints
        Write-Host ($script:ui.Text + $line + $script:ui.Reset + (Get-ActionColor $s.Action) + ('{0,-7}' -f $s.Action) + $script:ui.Reset + $script:ui.Text + '  ' + $subj + $script:ui.Reset)
    }
    foreach ($k in $certs.Keys) {
        $c = $certs[$k].Cert
        Write-UiCaption ('SHA-256 ' + (Get-CertSha256 -Cert $c).Substring(0, 16) + '...  issuer ' + $c.Issuer + '  expires ' + $c.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd'))
    }

    $needed = @($sites | Where-Object { $_.Action -eq 're-wrap' })
    if ($needed.Count -eq 0) {
        Write-Host ''
        Write-UiOk ('No CA:TRUE certificate in the document: the UAG accepts it as published. ' +
            'Nothing written.')
        Write-AuditEntry -Outcome SUCCESS -Stage 'Inspect' -Rows 0 -Detail ('acceptable as published: ' + $inPath)
        $script:ExitCode = 0
        if ($PassThru) { foreach ($s in $sites) { Write-SiteObject -Site $s -NewThumbprint '' -Spki ($(if ($certs.ContainsKey($s.Normalized)) { $certs[$s.Normalized].Spki } else { '' })) -OutputPath '' } }
        return
    }
    if ($ReportOnly) {
        Write-Host ''
        Write-UiNote (('{0} certificate value(s) need re-wrapping; nothing written (-ReportOnly).') -f $needed.Count)
        Write-AuditEntry -Outcome SUCCESS -Stage 'ReportOnly' -Rows $needed.Count -Detail ('re-wrap needed: ' + $inPath)
        $script:ExitCode = 2
        if ($PassThru) { foreach ($s in $sites) { Write-SiteObject -Site $s -NewThumbprint '' -Spki ($(if ($certs.ContainsKey($s.Normalized)) { $certs[$s.Normalized].Spki } else { '' })) -OutputPath '' } }
        return
    }

    # -- output path ---------------------------------------------------------
    $stem = [IO.Path]::GetFileNameWithoutExtension($inPath)
    $defaultName = $stem + '-rewrapped.xml'
    $outPath = $null
    if ([string]::IsNullOrWhiteSpace($OutputPath)) {
        $outPath = Join-Path (Split-Path -Parent $inPath) $defaultName
    } else {
        $v = $OutputPath.Trim()
        if ((Test-Path -LiteralPath $v -PathType Container) -or $v.EndsWith([IO.Path]::DirectorySeparatorChar) -or $v.EndsWith('/')) {
            $v = Join-Path $v $defaultName
        }
        $outPath = $v
    }
    $outDir = Split-Path -Parent $outPath
    if ($outDir -and -not (Test-Path -LiteralPath $outDir)) { $null = New-Item -ItemType Directory -Path $outDir -Force }
    $outPath = [IO.Path]::GetFullPath($outPath)
    if ([string]::Equals($outPath, $inPath, [StringComparison]::OrdinalIgnoreCase)) {
        Stop-Run -Message 'The output path is the input file; the source is never overwritten. Choose another -OutputPath.' -Stage 'Output'
    }
    if ((Test-Path -LiteralPath $outPath) -and -not $Force) {
        Stop-Run -Message ("Output file exists (use -Force to overwrite): " + $outPath) -Stage 'Output'
    }

    # -- re-wrap -------------------------------------------------------------
    if ($Subject) {
        try { $null = [System.Security.Cryptography.X509Certificates.X500DistinguishedName]::new($Subject) }
        catch { Stop-Run -Message ("-Subject is not a valid X.500 name (" + $_.Exception.Message + "): " + $Subject) -Stage 'ReWrap' -Record $_ }
    }
    Write-UiSection 'RE-WRAP'
    foreach ($k in @($certs.Keys)) {
        $info = $certs[$k]
        if ($info.Action -ne 're-wrap') { continue }
        $dn = if ($Subject) { $Subject } else { Get-DefaultSubject -Cert $info.Cert }
        $new = $null
        try { $new = New-LeafWrappedCertificate -Cert $info.Cert -SubjectDn $dn -Years $ValidityYears -IssuerDn $script:IssuerDn }
        catch { Stop-Run -Message ("Cannot build the re-wrapped certificate (" + $_.Exception.Message + ").") -Stage 'ReWrap' -Record $_ }
        $newSpki = Get-SpkiHash -Cert $new
        if ($newSpki -ne $info.Spki) {
            Stop-Run -Message 'Public key mismatch after the re-wrap; nothing written. The IdP''s signatures would not verify.' -Stage 'ReWrap'
        }
        if ((Get-BasicConstraintState -Cert $new) -ne 'CA:FALSE') {
            Stop-Run -Message 'The re-wrapped certificate did not come out CA:FALSE; nothing written.' -Stage 'ReWrap'
        }
        $info.New    = $new
        $info.NewB64 = [Convert]::ToBase64String($new.RawData)
        Write-UiLine   ('Original  : ' + $info.Cert.Subject + '  [' + $info.State + ']')
        Write-UiLine   ('New       : ' + $new.Subject)
        Write-UiLine   ('Issuer    : ' + $new.Issuer + '  (throwaway key, discarded)')
        Write-UiLine   ('Valid     : ' + $new.NotBefore.ToUniversalTime().ToString('yyyy-MM-dd') + ' to ' + $new.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd') + ' UTC  [CA:FALSE, digitalSignature]')
        Write-UiLine   ('SHA-256   : ' + (Get-CertSha256 -Cert $new))
        Write-UiOkLine ('Public key: unchanged (SPKI SHA-256 ' + $info.Spki.Substring(0, 16) + '...)')
        Write-Host ''
    }

    # -- splice (highest offset first so earlier offsets stay valid) ---------
    $text = $doc.Text
    $replaced = 0
    foreach ($s in ($sites | Sort-Object ValueIndex -Descending)) {
        if ($s.Action -ne 're-wrap') { continue }
        $newB64 = $certs[$s.Normalized].NewB64
        $text = $text.Substring(0, $s.ValueIndex) + $newB64 + $text.Substring($s.ValueIndex + $s.ValueLength)
        $replaced++
    }

    # -- validate the result before writing ---------------------------------
    $outXml = $null
    try { $outXml = ConvertTo-XmlDocument -Text $text }
    catch { Stop-Run -Message ("The re-wrapped document is not well-formed XML (" + $_.Exception.Message + "); nothing written.") -Stage 'Validate' -Record $_ }
    if ($outXml.DocumentElement.GetAttribute('entityID') -ne $entityId) {
        Stop-Run -Message 'The entity ID changed during the re-wrap; nothing written.' -Stage 'Validate'
    }
    $outCertElements = $outXml.GetElementsByTagName('X509Certificate', 'http://www.w3.org/2000/09/xmldsig#').Count
    if ($outCertElements -ne $inCertElements) {
        Stop-Run -Message ("The X509Certificate element count changed (" + $inCertElements + " to " + $outCertElements + "); nothing written.") -Stage 'Validate'
    }
    $check = Get-CertificateSites -Text $text
    foreach ($s in $sites) {
        if ($s.Action -ne 're-wrap') { continue }
        $after = $check | Where-Object { $_.Site -eq $s.Site } | Select-Object -First 1
        $c = ConvertTo-X509 -Der ([Convert]::FromBase64String($after.Normalized))
        if ((Get-BasicConstraintState -Cert $c) -ne 'CA:FALSE' -or (Get-SpkiHash -Cert $c) -ne $certs[$s.Normalized].Spki) {
            Stop-Run -Message ("Read-back of site " + $s.Site + " failed (CA flag or key); nothing written.") -Stage 'Validate'
        }
    }
    $sameOutside = (($doc.Text -replace '(<(?:[\w.\-]+:)?X509Certificate\b[^>]*>)[^<]*', '$1') -eq
                    ($text     -replace '(<(?:[\w.\-]+:)?X509Certificate\b[^>]*>)[^<]*', '$1'))
    if (-not $sameOutside) {
        Stop-Run -Message 'The document changed outside the certificate values; nothing written.' -Stage 'Validate'
    }

    # -- write ---------------------------------------------------------------
    $pre  = $doc.Encoding.GetPreamble()
    $body = $doc.Encoding.GetBytes($text)
    $all  = [byte[]]::new($pre.Length + $body.Length)
    [Array]::Copy($pre, 0, $all, 0, $pre.Length)
    [Array]::Copy($body, 0, $all, $pre.Length, $body.Length)
    try { [IO.File]::WriteAllBytes($outPath, $all) }
    catch { Stop-Run -Message ("Cannot write the output (" + $_.Exception.Message + "): " + $outPath) -Stage 'Write' -Record $_ }
    $outHash = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($all)).ToLowerInvariant()

    Write-UiSection 'RESULT'
    Write-UiOkLine ('Wrote     : ' + $outPath)
    Write-UiLine   ('Size      : ' + $all.Length + ' bytes, ' + $doc.EncodingName + ', ' + $doc.Newline + ' (as the input)')
    Write-UiLine   ('SHA-256   : ' + $outHash)
    Write-UiLine   ('Replaced  : ' + $replaced + ' certificate value(s); entity ID and every other byte unchanged')
    Write-Host ''
    Write-UiInfo ('Next: upload the file as the IdP metadata (Identity Bridging / Authentication ' +
        'Settings) or point [IDPExternalMetadataN] metadataXmlFile at it, then check ' +
        'admin.log for "Registering 1 IDP verification certificate(s)". Rebuild it ' +
        'whenever the IdP rotates its signing key.')
    Write-Host ''
    Write-UiInfo ('Interim measure for UAG 26.06 to 26.09.0 (UAG-14582). On 26.09.1 and later upload the ' +
        'original metadata and turn admin SAML off and on once. Keep the session open while you ' +
        'prove the login from a second browser, then retire this file.')
    Write-Host ''

    Write-AuditEntry -Outcome SUCCESS -Stage 'ReWrap' -Rows $replaced -Detail ('in=' + $inPath + ' out=' + $outPath + ' sha256=' + $outHash)
    $script:ExitCode = 0
    if ($PassThru) {
        foreach ($s in $sites) {
            $nt = if ($s.Action -eq 're-wrap') { Get-CertSha256 -Cert $certs[$s.Normalized].New } else { '' }
            $sp = if ($certs.ContainsKey($s.Normalized)) { $certs[$s.Normalized].Spki } else { '' }
            Write-SiteObject -Site $s -NewThumbprint $nt -Spki $sp -OutputPath $outPath
        }
    }
}

function Write-SiteObject {
    param($Site, [string]$NewThumbprint, [string]$Spki, [string]$OutputPath)
    [pscustomobject]@{
        Site               = $Site.Site
        Use                = $Site.Use
        Subject            = $Site.Subject
        BasicConstraints   = $Site.BasicConstraints
        Action             = $Site.Action
        OriginalThumbprint = $Site.OriginalThumbprint
        NewThumbprint      = $NewThumbprint
        PublicKeySha256    = $Spki
        OutputPath         = $OutputPath
    }
}

# ---------------------------------------------------------------------------
# Entry point - the notice prints first, in every mode
# ---------------------------------------------------------------------------

Initialize-UiStyle
Show-LaunchNotice
if ($Help) { Show-Help; exit 0 }

$script:AuditPath = Resolve-LogPath -Value $AuditLog -DefaultName 'Repair-UagIdpMetadata-audit.log'
$script:ErrorPath = Resolve-LogPath -Value $ErrorLog -DefaultName 'Repair-UagIdpMetadata-errors.log'

# Switch conflicts, reported before any work; a clean command line prints nothing.
if ($ReportOnly) {
    foreach ($p in 'OutputPath', 'Force', 'ValidityYears', 'Subject') {
        if ($PSBoundParameters.ContainsKey($p)) {
            Write-UiNote ("[ignored] -$p has no effect with -ReportOnly (nothing is written).")
        }
    }
}

try {
    Invoke-Main
} catch {
    if (-not $script:Stopped) {
        Write-ErrorEntry -Message ('Unexpected failure: ' + $_.Exception.Message) -Stage 'Run' -Record $_
        Write-AuditEntry -Outcome FAILED -Stage 'Run' -Detail $_.Exception.Message
        $script:ExitCode = 1
    }
}
exit $script:ExitCode
