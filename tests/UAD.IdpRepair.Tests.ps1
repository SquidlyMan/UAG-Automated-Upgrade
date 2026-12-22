# UAG-Automated-Deploy.ps1: the IdP metadata repair offer (UAG-14582). UAG
# 26.06 to 26.09.0 drop an IdP signing certificate marked CA:TRUE in the admin
# SAML provider (26.09.1 takes it, since 0.11.17); the suite offers the re-wrap of Repair-UagIdpMetadata.ps1
# (lifted by copy) at Export, at Import and in the dry run of Deploy and
# Cycle, behind -RepairIdpMetadata or one question per run. Covered here: the
# lifted blocks against their reference, the re-wrap of a text, of a file and
# of a base64 value, the affected-release rule, the consent, the Deploy plan
# and the prepared INI, Import cases (a) and (b), the early stop of a cycle
# row, the Export copies, the resume and the help.
# Every certificate is made in memory when the tests run; no key is ever in a
# file. Stubs stand in for every web cmdlet; nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-idprepair-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    # Console lines wrap at 78 columns: the text on one line, every whitespace run one blank.
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }

    # ---- Certificates and metadata, made in memory ---------------------------------------------
    function New-TestCert {
        # A self-signed certificate as base64 DER. -Ca: 'true', 'false' or 'absent' (no Basic
        # Constraints extension). The key lives inside this function only.
        param([ValidateSet('RSA', 'ECDSA')][string]$Kind = 'RSA', [ValidateSet('true', 'false', 'absent')][string]$Ca = 'true', [string]$Subject = 'CN=idp.example.test, O=Example', [int]$Days = 400)
        $sha = [System.Security.Cryptography.HashAlgorithmName]::SHA256
        $key = $null; $x = $null
        try {
            if ($Kind -eq 'RSA') {
                $key = [System.Security.Cryptography.RSA]::Create(2048)
                $req = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new($Subject, $key, $sha, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
            } else {
                $key = [System.Security.Cryptography.ECDsa]::Create([System.Security.Cryptography.ECCurve+NamedCurves]::nistP256)
                $req = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new($Subject, $key, $sha)
            }
            if ($Ca -ne 'absent') { $req.CertificateExtensions.Add([System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new(($Ca -eq 'true'), $false, 0, $true)) }
            $x = $req.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddDays($Days))
            return [Convert]::ToBase64String($x.RawData)
        } finally { if ($x) { $x.Dispose() }; if ($key) { $key.Dispose() } }
    }
    function Get-CertFacts([string]$B64) {
        $x = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String(($B64 -replace '\s', '')))
        try {
            $ku = $x.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.15' } | Select-Object -First 1
            return [pscustomobject]@{ Ca = (Get-BasicConstraintState -Cert $x); Spki = (Get-SpkiHash -Cert $x); Subject = $x.Subject; Issuer = $x.Issuer; NotAfter = $x.NotAfter
                                      KeyUsage = $(if ($ku) { [string]([System.Security.Cryptography.X509Certificates.X509KeyUsageExtension]$ku).KeyUsages } else { '' }) }
        } finally { $x.Dispose() }
    }
    $script:CertRx = '<(?:[\w.\-]+:)?X509Certificate\b[^>]*>([^<]*)</'
    $script:StripRx = '(<(?:[\w.\-]+:)?X509Certificate\b[^>]*>)[^<]*'
    function Get-MetaCerts([string]$Xml) { return @([regex]::Matches($Xml, $script:CertRx) | ForEach-Object { $_.Groups[1].Value -replace '\s', '' }) }
    # The facts of the first certificate of a metadata document.
    function Get-MetaFacts([string]$Xml) { $all = @(Get-MetaCerts $Xml); return (Get-CertFacts $all[0]) }
    $script:Entity = 'https://idp.example.test/SAAS/API/1.0/GET/metadata/idp.xml'
    function New-TestMetadata {
        # SAML IdP metadata with one KeyDescriptor per certificate given; -SignatureCert adds an XML
        # Signature block carrying this certificate; -Eol is the line end of the document.
        param([string]$EntityId = $script:Entity, [string[]]$Signing = @(), [string[]]$Encryption = @(), [string[]]$NoUse = @(), [string]$SignatureCert = '', [string]$Eol = "`n", [switch]$Declaration)
        $kd = {
            param([string]$use, [string]$c)
            $attr = if ($use) { ' use="' + $use + '"' } else { '' }
            return ('  <md:KeyDescriptor' + $attr + '><ds:KeyInfo xmlns:ds="http://www.w3.org/2000/09/xmldsig#"><ds:X509Data><ds:X509Certificate>' + $c + '</ds:X509Certificate></ds:X509Data></ds:KeyInfo></md:KeyDescriptor>')
        }
        $l = [System.Collections.Generic.List[string]]::new()
        if ($Declaration) { $l.Add('<?xml version="1.0" encoding="UTF-8"?>') }
        $l.Add("<md:EntityDescriptor xmlns:md=`"urn:oasis:names:tc:SAML:2.0:metadata`" entityID=`"$EntityId`">")
        if ($SignatureCert) { $l.Add("<ds:Signature xmlns:ds=`"http://www.w3.org/2000/09/xmldsig#`"><ds:SignedInfo><ds:SignatureMethod Algorithm=`"http://www.w3.org/2001/04/xmldsig-more#rsa-sha256`"/></ds:SignedInfo><ds:SignatureValue>AAAA</ds:SignatureValue><ds:KeyInfo><ds:X509Data><ds:X509Certificate>$SignatureCert</ds:X509Certificate></ds:X509Data></ds:KeyInfo></ds:Signature>") }
        $l.Add(' <md:IDPSSODescriptor protocolSupportEnumeration="urn:oasis:names:tc:SAML:2.0:protocol">')
        foreach ($c in $Signing) { $l.Add((& $kd 'signing' $c)) }
        foreach ($c in $Encryption) { $l.Add((& $kd 'encryption' $c)) }
        foreach ($c in $NoUse) { $l.Add((& $kd '' $c)) }
        $l.Add('  <md:SingleSignOnService Binding="urn:oasis:names:tc:SAML:2.0:bindings:HTTP-Redirect" Location="https://idp.example.test/sso"/>')
        $l.Add(' </md:IDPSSODescriptor>')
        $l.Add('</md:EntityDescriptor>')
        return (($l -join $Eol) + $Eol)
    }
    function Get-FileSha([string]$Path) { return [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($Path))).ToLowerInvariant() }
    # One CA:TRUE certificate of each key type and their leaf twins, shared by the tests below.
    $script:RsaCa = New-TestCert -Kind RSA -Ca true
    $script:EcCa = New-TestCert -Kind ECDSA -Ca true -Subject 'CN=idp-ec.example.test'
    $script:RsaLeaf = New-TestCert -Kind RSA -Ca false -Subject 'CN=leaf.example.test'
    $script:RsaBare = New-TestCert -Kind RSA -Ca absent -Subject 'CN=bare.example.test'

    # ---- The console and the consent of a run ---------------------------------------------------
    $script:TConsole = $false
    $script:TAnswers = [System.Collections.Generic.Queue[string]]::new()
    $script:TAsked = 0
    function Test-UiInteractive { return [bool]$script:TConsole }
    function Read-Host { param([switch]$AsSecureString) $script:TAsked++; if ($script:TAnswers.Count -eq 0) { return $null }; return $script:TAnswers.Dequeue() }
    function Set-Console([bool]$On, [string[]]$Answers = @()) {
        $script:TConsole = $On; $script:UagNoGuide = $false; $script:TAsked = 0
        $script:TAnswers.Clear(); foreach ($a in $Answers) { $script:TAnswers.Enqueue($a) }
    }
    function Reset-Offer([bool]$Switch = $false) { $script:UagIdpRepair = @{ Switch = $Switch; Answer = $null; NoteShown = $false } }

    # ---- A deployment package, an INI turning admin SAML on and its metadata --------------------
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    foreach ($ova in 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova', 'euc-unified-access-gateway-25.03.0.0-1_OVF10.ova', 'uag.ova') { [IO.File]::WriteAllText((Join-Path $script:Pkg $ova), '') }
    $script:IniBase = "[General]`nname=%NAME%`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=192.0.2.30`nnetmask0=255.255.255.0`nip1=198.51.100.30`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
    $script:IniDir = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:IniDir -Force
    function Write-TestIni {
        # An INI with admin SAML on for -Entity and one [IDPExternalMetadata1] section pointing at
        # -Metadata; -KeyEntity writes the entityID key of the section ('' leaves it out).
        param([string]$Name, [string]$Metadata, [string]$Entity = $script:Entity, [string]$KeyEntity = $script:Entity, [string]$VmName = 'UAGSAML', [string]$Extra = '', [string]$Ova = '')
        $t = $script:IniBase.Replace('%NAME%', $VmName)
        if ($Ova) { $t = $t.Replace('./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova', "./$Ova") }
        $t += "`n[adminSAMLSettings]`nenable=true`nentityId=$Entity`n`n[IDPExternalMetadata1]`n$(if ($KeyEntity) { "entityID=$KeyEntity`n" })metadataXmlFile=$Metadata`n$Extra"
        $p = Join-Path $script:IniDir $Name
        [IO.File]::WriteAllText($p, $t, [Text.UTF8Encoding]::new($false))
        return $p
    }
    function Write-TestXml([string]$Name, [string]$Text) { $p = Join-Path $script:IniDir $Name; [IO.File]::WriteAllText($p, $Text, [Text.UTF8Encoding]::new($false)); return $p }
    function New-PRow([hashtable]$Over = @{}) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'saml.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = ''; VmName = '' }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    function New-PCtx([hashtable]$Over = @{}) {
        $c = @{ Interactive = $false; DeployDir = $script:Pkg; VcCred = $null; VCenter = ''; NoVCenterCheck = $true }
        foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
        return $c
    }
    function Get-TreeListing([string]$Dir) { return @(Get-ChildItem -LiteralPath $Dir -Recurse -File | ForEach-Object { "$($_.FullName)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" } | Sort-Object) }
    $script:CaXml = Write-TestXml 'idp.xml' (New-TestMetadata -Signing $script:RsaCa -Declaration)
    $script:SamlIni = Write-TestIni -Name 'saml.ini' -Metadata $script:CaXml
    function Get-SamlPlan([hashtable]$Ctx, [string]$Ini = $script:SamlIni, [hashtable]$Row = @{}) {
        return (Get-UagDeployPlan -Row (New-PRow $Row) -IniPath $Ini -DeployDir $script:Pkg -PackageRelease '26.09' -PrepareContext $Ctx)
    }

    # ---- The stub appliance of the import tests --------------------------------------------------
    $script:Full = Get-FixtureText 'json/settings-uag3-full.json'
    $script:Sys = Get-FixtureText 'xml/system-uag3.json'
    $script:Stats = Get-FixtureText 'xml/stats-running.xml'
    $script:Calls = [System.Collections.Generic.List[string]]::new()
    $script:PutBodies = [System.Collections.Generic.List[string]]::new()
    function Get-BodyText($Body) { if ($Body -is [byte[]]) { return [Text.Encoding]::UTF8.GetString($Body) } return [string]$Body }
    function New-Aggregate {
        # The full fixture with admin SAML set and the metadata of its IdP entry replaced.
        param([bool]$SamlOn, [string]$MetadataXml = '', [switch]$Bom)
        $o = $script:Full | ConvertFrom-Json -Depth 100
        $o.adminSAMLSettings.enable = $SamlOn
        $o.adminSAMLSettings.entityId = $(if ($SamlOn) { $script:Entity } else { '' })
        if ($MetadataXml) {
            $bytes = [Text.Encoding]::UTF8.GetBytes($MetadataXml)
            if ($Bom) { $bytes = [byte[]](0xEF, 0xBB, 0xBF) + $bytes }
            $o.idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[0].metadata = [Convert]::ToBase64String($bytes)
        }
        return ($o | ConvertTo-Json -Depth 100)
    }
    function Get-AggregateMetadataXml([string]$Json) {
        $md = [string]($Json | ConvertFrom-Json -Depth 100).idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[0].metadata
        return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($md)).TrimStart([char]0xFEFF)
    }
    function Merge-StoredRealms([string]$BodyText, [string]$StoreText) {
        $sent = $BodyText | ConvertFrom-Json -Depth 100
        $held = ($StoreText | ConvertFrom-Json -Depth 100).kerberosRealmSettingsList
        if ($null -ne $held) { $sent.kerberosRealmSettingsList = $held }
        return ($sent | ConvertTo-Json -Depth 100)
    }
    function Invoke-WebRequest {
        param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck, $SkipHttpErrorCheck)
        if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
        $script:Calls.Add("$Method $Uri")
        switch -Regex ("$Uri") {
            '^https://uag1-adm\.example\.test:9443/rest/v1/config/settings\?format=INI$' { return New-StubResponse -ContentType 'text/plain' -Content "[General]`nname=`n" }
            '^https://uag1-adm\.example\.test:9443/rest/v1/config/settings$' {
                if ($Method -eq 'PUT') { $script:PutBodies.Add((Get-BodyText $Body)); $script:Store = Merge-StoredRealms (Get-BodyText $Body) $script:Store }
                return New-StubResponse -ContentType 'application/json' -Content $script:Store
            }
            '^https://uag1-adm\.example\.test:9443/rest/v1/config/system$' { if ($Method -eq 'PUT') { $script:SysStore = Get-BodyText $Body }; return New-StubResponse -ContentType 'application/json' -Content $script:SysStore }
            '^https://uag1-adm\.example\.test:9443/rest/v1/config/authmethod/' { throw (New-StubHttpError -StatusCode 404) }
            '^https://uag1-adm\.example\.test:9443/rest/v1/config/sp-metadata$' { return New-StubResponse -ContentType 'application/json' -Content '{"items":[]}' }
            '^https://uag1-adm\.example\.test:9443/rest/v1/monitor/stats$' {
                if ($script:StatsText -eq 'FAIL') { throw (New-StubHttpError -StatusCode 503) }
                return New-StubResponse -ContentType 'application/xml' -Content $script:StatsText
            }
            default { throw "STUB: unexpected $Method $Uri" }
        }
    }
    function New-ImportRow([string]$Json, [string]$Name = 'UAG1') {
        $o = $Json | ConvertFrom-Json -Depth 100
        return [pscustomobject]@{ Name = $Name; Environment = 'Prod'; Fqdn = 'uag1-adm.example.test'; Port = 9443; AuthMode = 'Basic'; Line = 2
                                  Json = 'x.json'; Text = $Json; Object = $o; AuthMethodFiles = @(); QuiesceMode = (Get-UagSettingsFlag -Settings $o -Path 'systemSettings.quiesceMode')
                                  AdminSaml = (Get-UagSettingsFlag -Settings $o -Path 'adminSAMLSettings.enable'); FileIdentity = (Get-UagIdentity $o) }
    }
    function New-ImportCtx([hashtable]$Over = @{}) {
        $run = Join-Path $script:Work ("irun-" + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $c = @{ RunDir = $run; Credential = [pscredential]::new('admin', (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force)); Stamp = '20261118-120000'
                TimeoutSec = 30; SkipCertificateCheck = $false; AllowCrossAppliance = $false; AllowAdminSamlChange = $false; ClearQuiesceMode = $false; NoSideObjects = $true
                SettleTimeoutMinutes = 0; SettleStableCount = 1; SettlePollSeconds = 5
                BackupOptions = @{ Stamp = '20261118-120000'; TimeoutSec = 30; Redact = $false; AdminUIINI = $false; NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = ''; NoIni = $false } }
        foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
        return $c
    }
    function Invoke-Import([string]$FileJson, [string]$LiveJson, [hashtable]$Ctx, [string]$Name = 'UAG1') {
        # One import row against the stub appliance holding -LiveJson. Returns the row result; the
        # console text is in $script:IOut, the PUT bodies in $script:PutBodies.
        $script:Store = $LiveJson; $script:SysStore = $script:Sys
        $script:Calls.Clear(); $script:PutBodies.Clear()
        $row = New-ImportRow -Json $FileJson -Name $Name
        $lines = . { $script:IRes = Invoke-UagImportRow -Row $row -Context $Ctx } 6>&1 | ForEach-Object { "$_" }
        $script:IOut = Flat $lines
        return $script:IRes
    }
    $script:CaMeta = New-TestMetadata -Signing $script:RsaCa -Declaration
    $script:FileOn = New-Aggregate -SamlOn $true -MetadataXml $script:CaMeta      # admin SAML on, CA:TRUE metadata
    $script:LiveOff = New-Aggregate -SamlOn $false -MetadataXml $script:CaMeta    # the same appliance with admin SAML off
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'The lifted blocks of Repair-UagIdpMetadata.ps1 against their reference' -Skip:(-not ((Test-Path (Join-Path $PSScriptRoot '..' 'tools' 'Compare-LiftedBlocks.ps1')) -and ((Test-Path (Join-Path $PSScriptRoot '..' 'Reference' 'Repair-UagIdpMetadata.ps1')) -or (Test-Path (Join-Path $PSScriptRoot '..' 'companions' 'Repair-UagIdpMetadata.ps1'))))) {
    BeforeAll {
        $script:Tool = Join-Path $script:RepoRoot 'tools' 'Compare-LiftedBlocks.ps1'
        $script:Lifted = @('Read-TextDocument', 'ConvertTo-XmlDocument', 'Get-CertificateSites', 'ConvertTo-X509', 'Get-BasicConstraintState', 'Get-SpkiHash', 'Get-CertSha256', 'Get-DefaultSubject', 'New-LeafWrappedCertificate')
        $script:Rows = @(& $script:Tool -PassThru -Quiet)
    }
    It 'carries the nine functions byte for byte, each compared against the reference file its Source line names, with the version of the file' {
        $mine = @($script:Rows | Where-Object Source -eq 'Repair-UagIdpMetadata.ps1')
        @($mine | ForEach-Object Name) | Should -Be $script:Lifted
        @($mine | Where-Object { $_.Result -ne 'same' -or $_.Mode -ne 'verbatim' }) | Should -BeNullOrEmpty
        @($mine | ForEach-Object Version | Select-Object -Unique) | Should -Be @('1.04')
        foreach ($m in $mine) { $m.Cited | Should -Be $m.Actual }
    }
    It 'still reports the 48 Certificate Manager blocks with no drift, and exits 0' {
        $cm = @($script:Rows | Where-Object Source -eq 'Get-UAGServerCertificate.ps1')
        $cm.Count | Should -Be 48
        @($cm | Where-Object { $_.Result -notin @('same', 'adapted, parameters equal') }) | Should -BeNullOrEmpty
        $out = @('' | & pwsh -NoLogo -NoProfile -File $script:Tool 2>&1 | ForEach-Object { "$_" })
        $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
        ($out -join "`n") | Should -Match 'Get-UAGServerCertificate\.ps1 v1\.09: 48 lifted block\(s\): \d+ verbatim, \d+ adapted, 0 with drift or a stale citation\.'
        ($out -join "`n") | Should -Match 'Repair-UagIdpMetadata\.ps1 v1\.04: 9 lifted block\(s\): 9 verbatim, 0 adapted, 0 with drift or a stale citation\.'
    }
    It 'reports a changed block, a stale version and a reference file which is not there, and exits 1' {
        $text = [IO.File]::ReadAllText($script:Script)
        $bad = Join-Path $script:Work 'drifted.ps1'
        $changed = $text.Replace('# SHA-256 of the SubjectPublicKeyInfo: the identity of the key itself.', '# SHA-256 of the SubjectPublicKeyInfo.')
        $changed = $changed.Replace('# Source: Repair-UagIdpMetadata.ps1 v1.04, lines 561-565', '# Source: Repair-UagIdpMetadata.ps1 v1.00, lines 561-565')
        $changed = $changed.Replace('# Source: Repair-UagIdpMetadata.ps1 v1.04, lines 536-541', '# Source: No-Such-Tool.ps1 v1.01, lines 536-541')
        $changed | Should -Not -Be $text
        [IO.File]::WriteAllText($bad, $changed, [Text.UTF8Encoding]::new($true))
        $rows = @(& $script:Tool -Suite $bad -PassThru -Quiet)
        ($rows | Where-Object Name -eq 'Get-SpkiHash').Result | Should -Match '^DRIFT at function line 2$'
        ($rows | Where-Object Name -eq 'Get-CertSha256').Result | Should -Be 'STALE version (reference is v1.04)'
        ($rows | Where-Object Name -eq 'ConvertTo-X509').Result | Should -Be 'MISSING reference file No-Such-Tool.ps1 (looked for in Reference/ and companions/)'
        @($rows | Where-Object { $_.Source -eq 'Get-UAGServerCertificate.ps1' -and $_.Result -notin @('same', 'adapted, parameters equal') }) | Should -BeNullOrEmpty
        $null = @('' | & pwsh -NoLogo -NoProfile -File $script:Tool -Suite $bad -Quiet 2>&1)
        $LASTEXITCODE | Should -Be 1
    }
    It 'keeps the lifted names inside the one lifted region, with the two names the blocks read defined outside it' {
        $text = [IO.File]::ReadAllText($script:Script)
        $start = $text.IndexOf('# region Lifted'); $end = $text.IndexOf('# endregion Lifted')
        $text.Substring($start, 120) | Should -Match 'Get-UAGServerCertificate\.ps1 v1\.09 and Repair-UagIdpMetadata\.ps1 v1\.04'
        foreach ($n in $script:Lifted) { $i = $text.IndexOf("function $n {"); $i | Should -BeGreaterThan $start; $i | Should -BeLessThan $end }
        $script:Marker | Should -Be ' (re-wrapped CA:FALSE)'
        $script:UagIdpRepairIssuerDn | Should -Be 'CN=throwaway signer for re-wrapped IdP key'
        $text.IndexOf('$script:Marker = ') | Should -BeLessThan $start -Because 'the assignment is authored code, in the adapters part'
    }
}

Describe 'Repair-UagIdpMetadataText: the re-wrap of a metadata text' {
    It 're-wraps a CA:TRUE <Kind> signing certificate: CA:FALSE, the same public key, the entityID kept, the text equal outside the certificate values' -ForEach @(@{ Kind = 'RSA' }, @{ Kind = 'ECDSA' }) {
        $orig = if ($Kind -eq 'RSA') { $script:RsaCa } else { $script:EcCa }
        $xml = New-TestMetadata -Signing $orig -Declaration -Eol "`r`n"
        $r = Repair-UagIdpMetadataText -Text $xml
        $r.Needed | Should -BeTrue; $r.SigningNeeded | Should -BeTrue
        $r.Replaced | Should -Be 1
        $r.EntityId | Should -Be $script:Entity
        $r.HasSignature | Should -BeFalse
        $new = @(Get-MetaCerts $r.Text)
        $new.Count | Should -Be 1
        $new[0] | Should -Not -Be $orig
        $before = Get-CertFacts $orig; $after = Get-CertFacts $new[0]
        $before.Ca | Should -Be 'CA:TRUE'
        $after.Ca | Should -Be 'CA:FALSE'
        $after.Spki | Should -Be $before.Spki -Because 'the re-wrap keeps the public key of the identity provider'
        $after.KeyUsage | Should -Be 'DigitalSignature'
        $after.Issuer | Should -Be 'CN=throwaway signer for re-wrapped IdP key'
        $after.Subject | Should -Match '\(re-wrapped CA:FALSE\)'
        [string]::Equals(($xml -replace $script:StripRx, '$1'), ($r.Text -replace $script:StripRx, '$1'), [StringComparison]::Ordinal) | Should -BeTrue -Because 'nothing outside the certificate values moves'
        $r.Text | Should -Match "`r`n" -Because 'the line ends stay'
        ([xml]$r.Text).DocumentElement.GetAttribute('entityID') | Should -Be $script:Entity
        @($r.Certificates).Count | Should -Be 1
        $c = $r.Certificates[0]
        $c.OriginalSubject | Should -Be $before.Subject; $c.NewSubject | Should -Be $after.Subject
        $c.SpkiSha256 | Should -Be $before.Spki
        $c.OriginalSha256 | Should -Match '^[0-9A-F]{64}$'; $c.NewSha256 | Should -Match '^[0-9A-F]{64}$'; $c.NewSha256 | Should -Not -Be $c.OriginalSha256
        $c.Use | Should -Be 'signing'
        ([datetime]$c.NotAfter).ToUniversalTime() | Should -BeGreaterThan ([datetime]::UtcNow.AddYears(9))
        # The repaired text needs nothing more.
        (Repair-UagIdpMetadataText -Text $r.Text).Needed | Should -BeFalse
    }
    It 'replaces every copy of one certificate with one new certificate, and honors -ValidityYears' {
        $xml = New-TestMetadata -Signing $script:RsaCa -Encryption $script:RsaCa
        $r = Repair-UagIdpMetadataText -Text $xml -ValidityYears 2
        $r.Replaced | Should -Be 2
        @($r.Certificates).Count | Should -Be 1
        $r.Certificates[0].Use | Should -Be 'signing, encryption'
        $new = @(Get-MetaCerts $r.Text)
        $new[0] | Should -Be $new[1]
        ([datetime]$r.Certificates[0].NotAfter).ToUniversalTime() | Should -BeLessThan ([datetime]::UtcNow.AddYears(3))
        ([datetime]$r.Certificates[0].NotAfter).ToUniversalTime() | Should -BeGreaterThan ([datetime]::UtcNow.AddYears(1))
    }
    It 'takes a certificate value wrapped over several lines, and one under another namespace prefix' {
        $wrapped = "`r`n      " + (($script:RsaCa -split '(.{64})' | Where-Object { $_ }) -join "`r`n      ") + "`r`n    "
        $xml = (New-TestMetadata -Signing 'PLACEHOLDER' -Eol "`r`n").Replace('PLACEHOLDER', $wrapped).Replace('ds:', 'dsig:').Replace('xmlns:ds=', 'xmlns:dsig=')
        $xml | Should -Match '<dsig:X509Certificate>\r\n'
        $r = Repair-UagIdpMetadataText -Text $xml
        $r.Replaced | Should -Be 1
        $facts = Get-MetaFacts $r.Text
        $facts.Ca | Should -Be 'CA:FALSE'; $facts.Spki | Should -Be (Get-CertFacts $script:RsaCa).Spki
        [string]::Equals(($xml -replace $script:StripRx, '$1'), ($r.Text -replace $script:StripRx, '$1'), [StringComparison]::Ordinal) | Should -BeTrue
    }
    It 'leaves a certificate inside an XML Signature block untouched and says the document is signed' {
        $xml = New-TestMetadata -Signing $script:RsaCa -SignatureCert $script:RsaCa
        $r = Repair-UagIdpMetadataText -Text $xml
        $r.HasSignature | Should -BeTrue
        $r.Replaced | Should -Be 1
        $after = @(Get-MetaCerts $r.Text)
        $after[0] | Should -Be $script:RsaCa -Because 'the first certificate sits inside the Signature block'
        $after[1] | Should -Not -Be $script:RsaCa
        (Get-CertFacts $after[1]).Ca | Should -Be 'CA:FALSE'
        $sigBefore = [regex]::Match($xml, '(?s)<ds:Signature\b.*?</ds:Signature>').Value
        [regex]::Match($r.Text, '(?s)<ds:Signature\b.*?</ds:Signature>').Value | Should -BeExactly $sigBefore
        # A document whose only CA:TRUE certificate sits inside the Signature block needs nothing.
        (Repair-UagIdpMetadataText -Text (New-TestMetadata -Signing $script:RsaLeaf -SignatureCert $script:RsaCa)).Needed | Should -BeFalse
    }
    It 'needs nothing for a leaf certificate and for one without Basic Constraints: the text comes back as it went in' {
        foreach ($c in $script:RsaLeaf, $script:RsaBare) {
            $xml = New-TestMetadata -Signing $c
            $r = Repair-UagIdpMetadataText -Text $xml
            $r.Needed | Should -BeFalse; $r.SigningNeeded | Should -BeFalse
            $r.Replaced | Should -Be 0
            $r.Text | Should -BeExactly $xml
            @($r.Certificates).Count | Should -Be 0
        }
    }
    It 'tells a signing certificate from an encryption-only one: the offer is triggered by the first, the re-wrap covers both' {
        $encOnly = Repair-UagIdpMetadataText -Text (New-TestMetadata -Signing $script:RsaLeaf -Encryption $script:EcCa) -InspectOnly
        $encOnly.Needed | Should -BeTrue
        $encOnly.SigningNeeded | Should -BeFalse -Because 'the provider drops verification certificates; an encryption certificate locks nobody out'
        (Repair-UagIdpMetadataText -Text (New-TestMetadata -NoUse $script:RsaCa) -InspectOnly).SigningNeeded | Should -BeTrue -Because 'a KeyDescriptor without a use signs as well'
        $both = Repair-UagIdpMetadataText -Text (New-TestMetadata -Signing $script:RsaCa -Encryption $script:EcCa)
        $both.Replaced | Should -Be 2
        @(Get-MetaCerts $both.Text | ForEach-Object { (Get-CertFacts $_).Ca }) | Should -Be @('CA:FALSE', 'CA:FALSE')
    }
    It '-InspectOnly re-wraps nothing and names the certificate' {
        $xml = New-TestMetadata -Signing $script:RsaCa
        $r = Repair-UagIdpMetadataText -Text $xml -InspectOnly
        $r.Needed | Should -BeTrue; $r.Replaced | Should -Be 0
        $r.Text | Should -BeExactly $xml
        $r.Certificates[0].NewSubject | Should -Be ''; $r.Certificates[0].NotAfter | Should -BeNullOrEmpty
        $r.Certificates[0].OriginalSubject | Should -Be (Get-CertFacts $script:RsaCa).Subject
    }
    It 'throws on a document which is not well-formed, on a DTD, and on a certificate value which is no certificate; nothing half-made comes back' {
        { Repair-UagIdpMetadataText -Text '<md:EntityDescriptor xmlns:md="urn:oasis:names:tc:SAML:2.0:metadata"><md:a></md:EntityDescriptor>' } | Should -Throw '*not well-formed XML*'
        { Repair-UagIdpMetadataText -Text '' } | Should -Throw '*not well-formed XML*'
        { Repair-UagIdpMetadataText -Text ('<!DOCTYPE x [<!ENTITY e "v">]>' + (New-TestMetadata -Signing $script:RsaCa)) } | Should -Throw '*not well-formed XML*'
        { Repair-UagIdpMetadataText -Text (New-TestMetadata -Signing 'QUJDRA==') } | Should -Throw '*certificate value 1 of the IdP metadata does not decode as an X.509 certificate*'
        # A re-wrap which fails half way throws; the caller gets no text.
        function New-LeafWrappedCertificate { param($Cert, $SubjectDn, $Years, $IssuerDn) throw 'stub: no certificate today' }
        $script:Half = $null
        { $script:Half = Repair-UagIdpMetadataText -Text (New-TestMetadata -Signing $script:RsaCa) } | Should -Throw '*the re-wrapped certificate cannot be built (stub: no certificate today)*'
        $script:Half | Should -BeNullOrEmpty
    }
    It 'refuses a re-wrap whose certificate comes out with another key or still CA:TRUE' {
        $other = $script:EcCa
        function New-LeafWrappedCertificate { param($Cert, $SubjectDn, $Years, $IssuerDn) return [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($other)) }
        { Repair-UagIdpMetadataText -Text (New-TestMetadata -Signing $script:RsaCa) } | Should -Throw '*the public key changed during the re-wrap*'
        $same = $script:RsaCa
        function New-LeafWrappedCertificate { param($Cert, $SubjectDn, $Years, $IssuerDn) return [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($same)) }
        { Repair-UagIdpMetadataText -Text (New-TestMetadata -Signing $script:RsaCa) } | Should -Throw '*did not come out CA:FALSE*'
    }
}

Describe 'Repair-UagIdpMetadataFile: the encoding, the byte-order mark and the line ends of the input' {
    It 'writes the copy in <Name> with the mark and the line ends of the input, to another path, and returns its SHA-256' -ForEach @(
        @{ Name = 'UTF-8 without a mark, LF'; Pre = [byte[]]@(); Enc = 'utf8'; Eol = "`n" }
        @{ Name = 'UTF-8 with a mark, CRLF'; Pre = [byte[]](0xEF, 0xBB, 0xBF); Enc = 'utf8'; Eol = "`r`n" }
        @{ Name = 'UTF-16 LE, CRLF'; Pre = [byte[]](0xFF, 0xFE); Enc = 'utf16'; Eol = "`r`n" }
    ) {
        $dir = Join-Path $script:Work ("file-" + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $dir -Force
        $xml = New-TestMetadata -Signing $script:RsaCa -Declaration -Eol $Eol
        $encoding = if ($Enc -eq 'utf16') { [Text.UnicodeEncoding]::new($false, $false) } else { [Text.UTF8Encoding]::new($false) }
        $in = Join-Path $dir 'idp.xml'
        [IO.File]::WriteAllBytes($in, [byte[]]($Pre + $encoding.GetBytes($xml)))
        $hashIn = Get-FileSha $in
        $out = Join-Path $dir 'sub' 'idp-rewrapped.xml'
        $r = Repair-UagIdpMetadataFile -Path $in -OutputPath $out
        $r.Written | Should -BeTrue; $r.OutputPath | Should -Be $out; $r.SourcePath | Should -Be $in
        Get-FileSha $in | Should -Be $hashIn -Because 'the input is never written'
        $bytes = [IO.File]::ReadAllBytes($out)
        if ($Pre.Length -gt 0) { @($bytes[0..($Pre.Length - 1)]) | Should -Be @($Pre) }
        else { $bytes[0] | Should -Be 0x3C -Because 'no mark was there, none is added' }
        $text = $encoding.GetString($bytes, $Pre.Length, $bytes.Length - $Pre.Length)
        [string]::Equals(($xml -replace $script:StripRx, '$1'), ($text -replace $script:StripRx, '$1'), [StringComparison]::Ordinal) | Should -BeTrue
        if ($Eol -eq "`r`n") { $text | Should -Not -Match '(?<!\r)\n' } else { $text | Should -Not -Match '\r' }
        (Get-MetaFacts $text).Ca | Should -Be 'CA:FALSE'
        $r.Sha256 | Should -Be (Get-FileSha $out)
        [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([byte[]]$r.Bytes)).ToLowerInvariant() | Should -Be $r.Sha256
    }
    It 'never writes to the input path, writes nothing without -OutputPath, with -InspectOnly or when nothing is needed' {
        $dir = Join-Path $script:Work ("file-" + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $dir -Force
        $in = Join-Path $dir 'idp.xml'
        [IO.File]::WriteAllText($in, (New-TestMetadata -Signing $script:RsaCa), [Text.UTF8Encoding]::new($false))
        $hashIn = Get-FileSha $in
        { Repair-UagIdpMetadataFile -Path $in -OutputPath $in } | Should -Throw '*the output path is the input file*'
        { Repair-UagIdpMetadataFile -Path $in -OutputPath (Join-Path $dir 'x' '..' 'IDP.XML') } | Should -Throw '*the output path is the input file*'
        $mem = Repair-UagIdpMetadataFile -Path $in
        $mem.Needed | Should -BeTrue; $mem.Written | Should -BeFalse; $mem.OutputPath | Should -Be ''
        $mem.Bytes.Length | Should -BeGreaterThan 100; $mem.Sha256 | Should -Match '^[0-9a-f]{64}$'
        $look = Repair-UagIdpMetadataFile -Path $in -OutputPath (Join-Path $dir 'look.xml') -InspectOnly
        $look.Needed | Should -BeTrue; $look.Written | Should -BeFalse; $look.Bytes | Should -BeNullOrEmpty
        $leaf = Join-Path $dir 'leaf.xml'
        [IO.File]::WriteAllText($leaf, (New-TestMetadata -Signing $script:RsaLeaf), [Text.UTF8Encoding]::new($false))
        $none = Repair-UagIdpMetadataFile -Path $leaf -OutputPath (Join-Path $dir 'leaf-rewrapped.xml')
        $none.Needed | Should -BeFalse; $none.Written | Should -BeFalse; $none.Sha256 | Should -Be ''
        @(Get-ChildItem $dir -File | ForEach-Object Name | Sort-Object) | Should -Be @('idp.xml', 'leaf.xml')
        Get-FileSha $in | Should -Be $hashIn
        # A file in a legacy code page is no UTF-8 text: refused, never decoded with replacement characters.
        $legacy = Join-Path $dir 'legacy.xml'
        [IO.File]::WriteAllBytes($legacy, [byte[]]([Text.Encoding]::UTF8.GetBytes('<a>') + [byte[]](0xE9) + [Text.Encoding]::UTF8.GetBytes('</a>')))
        { Repair-UagIdpMetadataFile -Path $legacy -InspectOnly } | Should -Throw '*not UTF-8 or UTF-16 text*'
    }
}

Describe 'Repair-UagIdpMetadataBase64: the metadata of an import body' {
    It 'decodes, re-wraps and encodes, keeping a UTF-8 byte-order mark when one is there' {
        $xml = New-TestMetadata -Signing $script:RsaCa -Declaration
        foreach ($bom in $false, $true) {
            $pre = [byte[]]@()
            if ($bom) { $pre = [byte[]](0xEF, 0xBB, 0xBF) }
            $b64 = [Convert]::ToBase64String([byte[]]($pre + [Text.Encoding]::UTF8.GetBytes($xml)))
            $r = Repair-UagIdpMetadataBase64 -Metadata $b64
            $r.Needed | Should -BeTrue; $r.Replaced | Should -Be 1
            $r.Metadata | Should -Not -Be $b64
            $out = [Convert]::FromBase64String($r.Metadata)
            if ($bom) { @($out[0..2]) | Should -Be @(0xEF, 0xBB, 0xBF) } else { $out[0] | Should -Be 0x3C }
            $text = [Text.Encoding]::UTF8.GetString($out, $pre.Length, $out.Length - $pre.Length)
            [string]::Equals(($xml -replace $script:StripRx, '$1'), ($text -replace $script:StripRx, '$1'), [StringComparison]::Ordinal) | Should -BeTrue
            (Get-MetaFacts $text).Spki | Should -Be (Get-CertFacts $script:RsaCa).Spki
            @($r.Bytes) | Should -Be @($out) -Because 'the bytes for the saved XML are the document the body carries'
            # The suite reads the result as the same IdP, no longer CA:TRUE (the comparison of 0.8.17).
            $k1 = Get-UagIdpSigningKeys -Metadata $b64; $k2 = Get-UagIdpSigningKeys -Metadata $r.Metadata
            $k2.Keys | Should -Be $k1.Keys; $k1.AnyCa | Should -BeTrue; $k2.AnyCa | Should -BeFalse
        }
    }
    It 'leaves a value alone when nothing is needed or with -InspectOnly, takes the XML itself, and refuses a value which is neither' {
        $leaf = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((New-TestMetadata -Signing $script:RsaLeaf)))
        $none = Repair-UagIdpMetadataBase64 -Metadata $leaf
        $none.Needed | Should -BeFalse; $none.Metadata | Should -BeExactly $leaf; $none.Bytes | Should -BeNullOrEmpty
        $ca = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((New-TestMetadata -Signing $script:RsaCa)))
        $look = Repair-UagIdpMetadataBase64 -Metadata $ca -InspectOnly
        $look.SigningNeeded | Should -BeTrue; $look.Metadata | Should -BeExactly $ca
        $inline = Repair-UagIdpMetadataBase64 -Metadata (New-TestMetadata -Signing $script:RsaCa)
        $inline.Metadata | Should -Match '^<md:EntityDescriptor'
        (Get-MetaFacts $inline.Metadata).Ca | Should -Be 'CA:FALSE'
        { Repair-UagIdpMetadataBase64 -Metadata 'not base64 at all !!' } | Should -Throw '*neither XML nor base64*'
        { Repair-UagIdpMetadataBase64 -Metadata ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('plain words'))) } | Should -Throw '*not well-formed XML*'
    }
}

Describe 'Test-UagIdpRepairRelease: 26.06 to 26.09.0, and a release which cannot be read' {
    It 'reads <Release> as affected: <Affected>' -ForEach @(
        @{ Release = '26.06'; Affected = $true }, @{ Release = '26.06.1'; Affected = $true }, @{ Release = '26.09.0'; Affected = $true }, @{ Release = '26.09'; Affected = $true }, @{ Release = '2606'; Affected = $true }, @{ Release = '2609'; Affected = $true }
        @{ Release = '26.09.1'; Affected = $false }, @{ Release = '26.09.2'; Affected = $false }, @{ Release = '26.12'; Affected = $false }, @{ Release = '27.03'; Affected = $false }, @{ Release = '2612'; Affected = $false }
        @{ Release = '26.03'; Affected = $false }, @{ Release = '25.12.1'; Affected = $false }, @{ Release = '25.03'; Affected = $false }, @{ Release = '2503'; Affected = $false }
        @{ Release = ''; Affected = $true }, @{ Release = '   '; Affected = $true }, @{ Release = 'unknown'; Affected = $true }
    ) {
        Test-UagIdpRepairRelease -Release $Release | Should -Be $Affected
    }
    It 'takes no release at all as affected, and reads the release of an OVA name' {
        Test-UagIdpRepairRelease -Release $null | Should -BeTrue
        Test-UagIdpRepairRelease -Release (Get-UagOvaRelease -Source 'euc-unified-access-gateway-25.03.0.0-1_OVF10.ova').Full | Should -BeFalse
        Test-UagIdpRepairRelease -Release (Get-UagOvaRelease -Source 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova').Full | Should -BeTrue
        Test-UagIdpRepairRelease -Release (Get-UagOvaRelease -Source 'euc-unified-access-gateway-26.09.1.0-1_OVF10.ova').Full | Should -BeFalse
    }
    It 'tells a release read without doubt as 26.09.1 or later from every other (0.11.17)' {
        foreach ($r in '26.09.1', '26.09.2', '26.12', '27.03.0', '2612') { Test-UagIdpReleaseFixed -Release $r | Should -BeTrue -Because $r }
        foreach ($r in '26.09.0', '26.09', '26.06.3', '25.12.1', '2609', '', '   ', 'unknown') { Test-UagIdpReleaseFixed -Release $r | Should -BeFalse -Because "'$r'" }
        Test-UagIdpReleaseFixed -Release $null | Should -BeFalse
    }
}

Describe 'Get-UagIdpRepairConsent: the switch, or one question per run' {
    It 'needs no question with -RepairIdpMetadata' {
        Reset-Offer $true; Set-Console $true @('no')
        Get-UagIdpRepairConsent | Should -BeTrue
        $script:TAsked | Should -Be 0
        Get-UagIdpRepairConsentOrigin | Should -Be '-RepairIdpMetadata'
    }
    It 'asks once on a console, takes the whole word yes alone, and remembers the answer for the run' {
        Reset-Offer; Set-Console $true @('y', 'yes', 'no')
        $out = . { $script:C1 = Get-UagIdpRepairConsent -About 'Something was found.' } 6>&1 | ForEach-Object { "$_" }
        $script:C1 | Should -BeTrue
        $script:TAsked | Should -Be 2 -Because 'a bare y is no answer to a question which must be typed in full'
        (Flat $out) | Should -Match 'Something was found\. UAG 26\.06 to 26\.09\.0 drop an IdP signing certificate marked CA:TRUE from the admin SAML provider \(UAG-14582, resolved in 26\.09\.1\)'
        (Flat $out) | Should -Match 'Re-wrap the IdP signing certificate as CA:FALSE for this run\? \(yes/no\):'
        Get-UagIdpRepairConsent | Should -BeTrue
        Get-UagIdpRepairConsent -MayAsk $false | Should -BeTrue -Because 'the yes of this run holds where nothing may be asked'
        $script:TAsked | Should -Be 2 -Because 'the question is never asked twice in one run'
        Get-UagIdpRepairConsentOrigin | Should -Be 'yes at the re-wrap question of this run'
    }
    It 'remembers a no as well' {
        Reset-Offer; Set-Console $true @('no', 'yes')
        (Get-UagIdpRepairConsent 6>$null) | Should -BeFalse
        (Get-UagIdpRepairConsent 6>$null) | Should -BeFalse
        $script:TAsked | Should -Be 1
        Get-UagIdpRepairConsentOrigin | Should -Be ''
    }
    It 'asks nothing with no console, with -NoGuide or where the caller says so, and remembers nothing then' {
        Reset-Offer; Set-Console $false @('yes')
        Get-UagIdpRepairConsent | Should -BeFalse
        Set-Console $true @('yes'); $script:UagNoGuide = $true
        Get-UagIdpRepairConsent | Should -BeFalse
        $script:UagNoGuide = $false
        Get-UagIdpRepairConsent -MayAsk $false | Should -BeFalse
        $script:TAsked | Should -Be 0
        $script:UagIdpRepair['Answer'] | Should -BeNullOrEmpty -Because 'a later place of the run with a console may still ask'
        (Get-UagIdpRepairConsent 6>$null) | Should -BeTrue
        $script:TAsked | Should -Be 1
    }
    It 'gives the interim note once per run' {
        Reset-Offer
        Get-UagIdpRepairNote | Should -Match 'interim measure for UAG 26\.06 to 26\.09\.0: UAG 26\.09\.1 and later take the metadata as the identity provider publishes it\. Until the upgrade the copy has to be built again whenever the identity provider rotates its signing key'
        Get-UagIdpRepairNote | Should -Be ''
    }
}

Describe 'Deploy and Cycle: the plan of an INI turning admin SAML on with CA:TRUE metadata' {
    BeforeEach { Reset-Offer; Set-Console $false }
    It 'with -RepairIdpMetadata: a pending fill for the pointer, the plan line saying the file would be written, and nothing written in the dry run' {
        Reset-Offer $true
        $before = Get-TreeListing $script:Work
        $plan = Get-SamlPlan (New-PCtx)
        @($plan.AllErrors) | Should -BeNullOrEmpty
        $plan.Prepared.Changed | Should -BeTrue
        $fill = @($plan.Prepared.Fills)[0]
        $fill.Section | Should -Be 'IDPExternalMetadata1'; $fill.Key | Should -Be 'metadataXmlFile'; $fill.Action | Should -Be 'pending'
        $fill.Value | Should -Be 'deploy/UAG1/idp-rewrapped.xml in the run folder (written at apply; the INI and idp.xml stay as they are)'
        $fill.Origin | Should -Match "^-RepairIdpMetadata, in place of the INI's pointer to idp\.xml: IdP '$([regex]::Escape($script:Entity))': 1 certificate value\(s\) re-wrapped as CA:FALSE over the same public key \(SPKI SHA-256 [0-9A-F]{16}\.\.\.\), valid until \d{4}-\d\d-\d\d \(the original until \d{4}-\d\d-\d\d\)$"
        $fill.Previous | Should -Be $script:CaXml
        $fill.Repair.FileName | Should -Be 'idp-rewrapped.xml'; $fill.Repair.Bytes.Length | Should -BeGreaterThan 100
        $plan.Prepared.Text | Should -BeExactly ([IO.File]::ReadAllText($script:SamlIni)) -Because 'the pointer is set when the apply writes the prepared INI; the text of the dry run is the INI'
        # 0.11.5: the fill under its consent, the facts of the re-wrap behind the value, the note in its group.
        $fill.Source | Should -BeExactly '-RepairIdpMetadata'; $fill.SourceDetail | Should -BeExactly ''
        $fill.Detail | Should -Match "^the INI points at idp\.xml; IdP '$([regex]::Escape($script:Entity))': 1 certificate value\(s\) re-wrapped as CA:FALSE over the same public key"
        $block = @(Get-UagPreparedLines -Plans @($plan))
        $block[0] | Should -BeExactly '  Prepared INI for UAG1: 1 key set'
        $block[1] | Should -BeExactly '    (saml.ini is the source; it is not written)'
        $block[3] | Should -BeExactly '    From -RepairIdpMetadata:'
        $block[4] | Should -BeExactly '      [IDPExternalMetadata1] metadataXmlFile' -Because 'a key longer than the key column stands on a line of its own'
        $block[5] | Should -BeExactly '        deploy/UAG1/idp-rewrapped.xml in the run folder (written at apply; the INI and idp.xml stay as they are)' -Because 'a value is never wrapped'
        $lines = Flat $block
        $lines | Should -Match ("deploy/UAG1/idp-rewrapped\.xml in the run folder \(written at apply; the INI and idp\.xml stay as they are\) \(the INI points at idp\.xml; IdP '$([regex]::Escape($script:Entity))': 1 certificate value\(s\) re-wrapped as CA:FALSE over the same public key \(SPKI SHA-256 [0-9A-F]{16}\.\.\.\), valid until \d{4}-\d\d-\d\d \(the original until \d{4}-\d\d-\d\d\)\) Notes: - the re-wrapped copy is an interim measure")
        @($block | Where-Object { $_ -match '^        \(the INI points at idp\.xml' }).Count | Should -Be 1 -Because 'the long detail wraps under the value, in its column'
        Get-TreeListing $script:Work | Should -Be $before -Because 'a dry run writes nothing: no copy, no prepared INI, and neither the INI nor the metadata file'
        @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'idp-rewrapped*' -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
        $script:TAsked | Should -Be 0
        # The note of the run is given once: a second row repaired in the same run carries none.
        @((Get-SamlPlan (New-PCtx) -Row @{ Name = 'UAG2' }).Prepared.Notes) | Should -BeNullOrEmpty
    }
    It 'on a console, yes at the one question: the same fill, the answer kept for the next row and for the second command line' {
        Set-Console $true @('yes')
        $ctx = New-PCtx @{ Interactive = $true }
        $out = . { $script:P1 = Get-SamlPlan $ctx } 6>&1 | ForEach-Object { "$_" }
        @($script:P1.AllErrors) | Should -BeNullOrEmpty
        (Flat $out) | Should -Match "The INI saml\.ini \(row UAG1\) turns admin SAML on, and the metadata of its admin IdP '$([regex]::Escape($script:Entity))' \(idp\.xml\) carries a signing certificate marked CA:TRUE \(the OVA is release 26\.09\.0\)\."
        @($script:P1.Prepared.Fills)[0].Origin | Should -Match '^yes at the re-wrap question of this run, in place of the INI''s pointer to idp\.xml'
        (Flat (Get-UagPreparedLines -Plans @($script:P1))) | Should -Match 'From the re-wrap question of this run \(answered yes\): \[IDPExternalMetadata1\] metadataXmlFile deploy/UAG1/idp-rewrapped\.xml '
        $ctx.Answers['RepairIdpMetadata'] | Should -BeTrue
        $p2 = Get-SamlPlan $ctx -Row @{ Name = 'UAG2' } 6>$null
        @($p2.AllErrors) | Should -BeNullOrEmpty
        $script:TAsked | Should -Be 1 -Because 'one question per run'
        $after = Get-UagGuideParametersAfterDryRun -Parameters ([ordered]@{ Mode = 'Deploy' }) -Context $ctx -Plans @($script:P1, $p2)
        @($after.Added) | Should -Contain '-RepairIdpMetadata'
        (Get-UagGuideCommandLine -Parameters $after.Parameters -ScriptName './x.ps1').CommandLine | Should -Match '-Mode Deploy -RepairIdpMetadata$'
        # A run given the switch adds nothing to the line: the parameter is there already.
        @((Get-UagGuideParametersAfterDryRun -Parameters ([ordered]@{ Mode = 'Deploy'; RepairIdpMetadata = $true }) -Context $ctx -Plans @()).Added) | Should -Not -Contain '-RepairIdpMetadata'
    }
    It 'on a console, no at the question: the row is refused, and so is the next row without a second question' {
        Set-Console $true @('no', 'yes')
        $ctx = New-PCtx @{ Interactive = $true }
        $p1 = Get-SamlPlan $ctx 6>$null
        (@($p1.AllErrors) -join "`n") | Should -Match 'Give -RepairIdpMetadata'
        $p1.Prepared.Changed | Should -BeFalse
        $ctx.Answers.ContainsKey('RepairIdpMetadata') | Should -BeFalse
        $p2 = Get-SamlPlan $ctx -Row @{ Name = 'UAG2' } 6>$null
        (@($p2.AllErrors) -join "`n") | Should -Match 'Give -RepairIdpMetadata'
        $script:TAsked | Should -Be 1
    }
    It 'with no console, and with a console the context does not let ask: the row error naming -RepairIdpMetadata, nothing asked' {
        foreach ($case in @(@{ Console = $false; Interactive = $false }, @{ Console = $true; Interactive = $false })) {
            Reset-Offer; Set-Console $case.Console @('yes')
            $plan = Get-SamlPlan (New-PCtx @{ Interactive = $case.Interactive })
            $e = @($plan.AllErrors) -join "`n"
            $e | Should -Be ("[IDPExternalMetadata1] metadataXmlFile: the signing certificate of the admin IdP '$($script:Entity)' is marked CA:TRUE (idp.xml); UAG 26.06 to 26.09.0 drop it (UAG-14582; the OVA is release 26.09.0), so the admin SAML login of the new appliance would fail while its INI turns the local admin off. " +
                'Give -RepairIdpMetadata (a copy re-wrapped as CA:FALSE over the same public key is written to the run folder and used for this deployment; the INI and the file stay as they are), or point the INI at metadata carrying a leaf signing certificate.')
            $e | Should -Not -Match ([regex]::Escape($script:IniDir)) -Because 'the file is named, never its folder'
            $plan.Prepared.Changed | Should -BeFalse
            $script:TAsked | Should -Be 0
        }
    }
    It 'does nothing for an OVA before 26.06, and takes an OVA whose name carries no release as affected' {
        $old = Write-TestIni -Name 'old.ini' -Metadata $script:CaXml -Ova 'euc-unified-access-gateway-25.03.0.0-1_OVF10.ova'
        $plan = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'old.ini' }) -IniPath $old -DeployDir $script:Pkg -PrepareContext (New-PCtx)
        @($plan.AllErrors) | Should -BeNullOrEmpty
        (@($plan.AllWarnings) -join "`n") | Should -Not -Match 'CA:TRUE|RepairIdpMetadata|UAG-14582'
        $plan.Prepared.Changed | Should -BeFalse
        # With the switch as well: nothing to do, no fill.
        Reset-Offer $true
        (Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'old.ini' }) -IniPath $old -DeployDir $script:Pkg -PrepareContext (New-PCtx)).Prepared.Changed | Should -BeFalse
        Reset-Offer
        $bare = Write-TestIni -Name 'bare.ini' -Metadata $script:CaXml -Ova 'uag.ova'
        $p2 = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'bare.ini' }) -IniPath $bare -DeployDir $script:Pkg -PrepareContext (New-PCtx)
        (@($p2.AllErrors) -join "`n") | Should -Match 'UAG-14582; the release of the OVA cannot be read from its name and is taken as one of 26\.06 to 26\.09\.0\)'
    }
    It 'takes an OVA of 26.09.1 or later as fixed (0.11.17): no fill, no error, nothing asked, one warning naming 1116-1; the switch makes no copy' {
        foreach ($ova in 'euc-unified-access-gateway-26.09.1.0-1_OVF10.ova', 'euc-unified-access-gateway-26.12.0.0-1_OVF10.ova') {
            [IO.File]::WriteAllText((Join-Path $script:Pkg $ova), '')
            $ini = Write-TestIni -Name 'fixed.ini' -Metadata $script:CaXml -Ova $ova
            foreach ($sw in $false, $true) {
                Reset-Offer $sw; Set-Console $true @('yes')
                $plan = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'fixed.ini' }) -IniPath $ini -DeployDir $script:Pkg -PrepareContext (New-PCtx @{ Interactive = $true })
                @($plan.AllErrors) | Should -BeNullOrEmpty -Because $ova
                $plan.Prepared.Changed | Should -BeFalse -Because 'the metadata is deployed as it is'
                $script:TAsked | Should -Be 0 -Because 'nothing is asked for such a release'
                $w = @($plan.AllWarnings | Where-Object { $_ -match 'UAG-14582' })
                $w.Count | Should -Be 1
                $w[0] | Should -Match 'which takes it \(UAG-14582, resolved in 26\.09\.1\), so the metadata is deployed as it is\.'
                $w[0] | Should -Match 'not yet proven in the lab \(docs/NOT-YET-PROVEN\.md, 1116-1\)'
                if ($sw) { $w[0] | Should -Match '-RepairIdpMetadata makes no copy for this release' } else { $w[0] | Should -Not -Match 'makes no copy' }
            }
        }
        # Metadata with a leaf signing certificate on 26.09.1: nothing to say.
        Reset-Offer; Set-Console $false
        $leafXml = Write-TestXml 'leaf-fixed.xml' (New-TestMetadata -Signing $script:RsaLeaf -Declaration)
        $leafIni = Write-TestIni -Name 'leaf-fixed.ini' -Metadata $leafXml -Ova 'euc-unified-access-gateway-26.09.1.0-1_OVF10.ova'
        $lp = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'leaf-fixed.ini' }) -IniPath $leafIni -DeployDir $script:Pkg -PrepareContext (New-PCtx)
        (@($lp.AllWarnings) -join "`n") | Should -Not -Match 'UAG-14582'
        # 26.09.0 stays affected: the error of the rule, naming the release with its patch level.
        $still = Write-TestIni -Name 'still.ini' -Metadata $script:CaXml
        (@((Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'still.ini' }) -IniPath $still -DeployDir $script:Pkg -PrepareContext (New-PCtx)).AllErrors) -join "`n") | Should -Match 'UAG 26\.06 to 26\.09\.0 drop it \(UAG-14582; the OVA is release 26\.09\.0\)'
    }
    It 'finds the section of the admin IdP by its entityID key, else by the entityID of the metadata file, relative to the uagdeploy folder' {
        # No entityID key: the root attribute of the file decides; the pointer is relative to the package folder.
        Copy-Item -LiteralPath $script:CaXml -Destination (Join-Path $script:Pkg 'rel-idp.xml')
        $rel = Write-TestIni -Name 'rel.ini' -Metadata './rel-idp.xml' -KeyEntity ''
        (@((Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'rel.ini' }) -IniPath $rel -DeployDir $script:Pkg -PrepareContext (New-PCtx)).AllErrors) -join "`n") | Should -Match '^\[IDPExternalMetadata1\] metadataXmlFile: the signing certificate of the admin IdP .* is marked CA:TRUE \(rel-idp\.xml\)'
        # The admin IdP is another one: the CA:TRUE metadata of this section locks no admin out.
        $other = Write-TestIni -Name 'other.ini' -Metadata $script:CaXml -Entity 'https://other-idp.example.test/meta'
        $po = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'other.ini' }) -IniPath $other -DeployDir $script:Pkg -PrepareContext (New-PCtx)
        (@($po.AllErrors) -join "`n") | Should -Not -Match 'RepairIdpMetadata'
        # Two sections: the one whose key names the admin IdP is taken, whatever its number.
        $leafXml = Write-TestXml 'leaf.xml' (New-TestMetadata -Signing $script:RsaLeaf -EntityId 'https://sp-idp.example.test/meta')
        $two = Write-TestIni -Name 'two.ini' -Metadata $leafXml -KeyEntity 'https://sp-idp.example.test/meta' -Extra "`n[IDPExternalMetadata2]`nentityID=$($script:Entity)`nmetadataXmlFile=$($script:CaXml)`n"
        (@((Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'two.ini' }) -IniPath $two -DeployDir $script:Pkg -PrepareContext (New-PCtx)).AllErrors) -join "`n") | Should -Match '^\[IDPExternalMetadata2\] metadataXmlFile: '
        # A section the module never reads (it stops at 100) is no section of the admin IdP.
        $far = Join-Path $script:IniDir 'far.ini'
        [IO.File]::WriteAllText($far, ([IO.File]::ReadAllText($script:SamlIni)).Replace('[IDPExternalMetadata1]', '[IDPExternalMetadata101]'))
        (@((Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'far.ini' }) -IniPath $far -DeployDir $script:Pkg -PrepareContext (New-PCtx)).AllErrors) -join "`n") | Should -Not -Match 'RepairIdpMetadata'
        # Admin SAML off: nothing.
        $off = Join-Path $script:IniDir 'off.ini'
        [IO.File]::WriteAllText($off, ([IO.File]::ReadAllText($script:SamlIni)).Replace("[adminSAMLSettings]`nenable=true", "[adminSAMLSettings]`nenable=false"))
        @((Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'off.ini' }) -IniPath $off -DeployDir $script:Pkg -PrepareContext (New-PCtx)).AllErrors) | Should -BeNullOrEmpty
        # Leaf metadata for the admin IdP: nothing, with or without the switch.
        $good = Write-TestIni -Name 'good.ini' -Metadata (Write-TestXml 'good.xml' (New-TestMetadata -Signing $script:RsaLeaf))
        Reset-Offer $true
        $pg = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'good.ini' }) -IniPath $good -DeployDir $script:Pkg -PrepareContext (New-PCtx)
        @($pg.AllErrors) | Should -BeNullOrEmpty; $pg.Prepared.Changed | Should -BeFalse
    }
    It 'warns about a document carrying an XML Signature, with and without consent' {
        $signed = Write-TestXml 'signed.xml' (New-TestMetadata -Signing $script:RsaCa -SignatureCert $script:RsaCa)
        $ini = Write-TestIni -Name 'signed.ini' -Metadata $signed
        foreach ($sw in $false, $true) {
            Reset-Offer $sw
            $plan = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'signed.ini' }) -IniPath $ini -DeployDir $script:Pkg -PrepareContext (New-PCtx)
            (@($plan.AllWarnings) -join "`n") | Should -Match '\[IDPExternalMetadata1\] metadataXmlFile \(signed\.xml\): the metadata carries an XML Signature\. The re-wrap edits a certificate value, which invalidates the signature \(a certificate inside the Signature block is left as it is\); what the appliance does with a signed document after such an edit is not tested'
            @($plan.AllErrors).Count | Should -Be $(if ($sw) { 0 } else { 1 })
        }
    }
    It 'keeps the rule of the prepared INI: an INI holding a credential-like value is not copied, the error names the keys' {
        Reset-Offer $true
        $ini = Write-TestIni -Name 'secret.ini' -Metadata $script:CaXml -Extra "`n[SnmpSettings]`nversion=V3`nauthPassword=Sn0wflake-Idp77`n"
        $plan = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'secret.ini' }) -IniPath $ini -DeployDir $script:Pkg -PrepareContext (New-PCtx)
        $e = @($plan.AllErrors) -join "`n"
        $e | Should -Match 'the INI holds a credential-like value \(\[SnmpSettings\] authPassword; hidden\) and the preparation changes the INI \(metadataXmlFile\)'
        $e | Should -Not -Match 'Sn0wflake-Idp77'
        { Save-UagPreparedIni -Plan $plan -RunDir (Join-Path $script:Work 'run-secret') } | Should -Throw '*is not written*'
        Test-Path (Join-Path $script:Work 'run-secret') | Should -BeFalse
    }
    It 'shows a re-wrap which fails as a row error of the dry run, and a metadata file it cannot inspect as a warning' {
        Reset-Offer $true
        function New-LeafWrappedCertificate { param($Cert, $SubjectDn, $Years, $IssuerDn) throw 'stub: no certificate today' }
        $plan = Get-SamlPlan (New-PCtx)
        (@($plan.AllErrors) -join "`n") | Should -Match '\[IDPExternalMetadata1\] metadataXmlFile \(idp\.xml\): the signing certificate of the admin IdP .* is marked CA:TRUE and its re-wrap failed \(the re-wrapped certificate cannot be built \(stub: no certificate today\)\)\. Nothing is deployed for this row'
        @($plan.Prepared.Fills) | Should -BeNullOrEmpty
        $junk = Write-TestXml 'junk.xml' (New-TestMetadata -Signing 'QUJDRA==')
        $ini = Write-TestIni -Name 'junk.ini' -Metadata $junk
        $pj = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'junk.ini' }) -IniPath $ini -DeployDir $script:Pkg -PrepareContext (New-PCtx)
        (@($pj.AllWarnings) -join "`n") | Should -Match '\[IDPExternalMetadata1\] metadataXmlFile \(junk\.xml\): the metadata of the admin IdP .* could not be inspected for a CA:TRUE signing certificate \(certificate value 1 of the IdP metadata does not decode'
    }
    It 'at apply writes the copy into the deploy folder of the row and the pointer into the prepared INI; the INI and the metadata file stay; a resume reuses both and asks nothing' {
        Reset-Offer $true
        $iniHash = Get-FileSha $script:SamlIni; $xmlHash = Get-FileSha $script:CaXml
        $plan = Get-SamlPlan (New-PCtx)
        $run = Join-Path $script:Work 'run-apply'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $out = . { $script:Written = Save-UagPreparedIni -Plan $plan -RunDir $run } 6>&1 | ForEach-Object { "$_" }
        $copy = Join-Path $run 'deploy' 'UAG1' 'idp-rewrapped.xml'
        $script:Written | Should -Be (Join-Path $run 'deploy' 'UAG1' 'UAGSAML.prepared.ini')
        Test-Path -LiteralPath $copy -PathType Leaf | Should -BeTrue
        (Flat $out) | Should -Match "re-wrapped: IdP '$([regex]::Escape($script:Entity))', idp\.xml: 1 certificate value\(s\) re-wrapped as CA:FALSE over the same public key \(SPKI SHA-256 [0-9A-F]{16}\.\.\.\), valid until \d{4}-\d\d-\d\d \(the original until \d{4}-\d\d-\d\d\); the copy: $([regex]::Escape($copy))"
        $facts = Get-MetaFacts ([IO.File]::ReadAllText($copy))
        $facts.Ca | Should -Be 'CA:FALSE'; $facts.Spki | Should -Be (Get-CertFacts $script:RsaCa).Spki
        [string]::Equals(([IO.File]::ReadAllText($script:CaXml) -replace $script:StripRx, '$1'), ([IO.File]::ReadAllText($copy) -replace $script:StripRx, '$1'), [StringComparison]::Ordinal) | Should -BeTrue
        # The prepared INI: the one line of the pointer differs, every other line is the administrator's.
        $src = [IO.File]::ReadAllLines($script:SamlIni); $prep = [IO.File]::ReadAllLines($script:Written)
        $prep.Count | Should -Be $src.Count
        $diff = @(for ($i = 0; $i -lt $src.Count; $i++) { if ($src[$i] -cne $prep[$i]) { $i } })
        $diff.Count | Should -Be 1
        $src[$diff[0]] | Should -Be "metadataXmlFile=$($script:CaXml)"
        $prep[$diff[0]] | Should -Be "metadataXmlFile=$copy"
        Get-FileSha $script:SamlIni | Should -Be $iniHash -Because 'the INI of the administrator is never written'
        Get-FileSha $script:CaXml | Should -Be $xmlHash -Because 'the metadata file of the administrator is never written'
        Get-UagPlanIniPath -Plan $plan | Should -Be $script:Written
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.prepare.result | Should -Be 'ok'
        @($st.steps.prepare.files) | Should -Be @($script:Written, $copy)
        $st.prepared.fills[0].key | Should -Be 'metadataXmlFile'; $st.prepared.fills[0].value | Should -Be $copy; $st.prepared.fills[0].action | Should -Be 'replaced'
        (Get-Content (Join-Path $run 'state' 'UAG1.json') -Raw) | Should -Not -Match 'MII[A-Za-z0-9+/]{40}' -Because 'the state file names the copy; it does not carry the certificate'
        (Get-Content (Join-Path $run 'run.log') -Raw) | Should -Match 'prepare UAG1 \[IDPExternalMetadata1\] metadataXmlFile: -RepairIdpMetadata, in place of the INI''s pointer to idp\.xml'
        # Safe to call again: the launchers do; nothing is written twice.
        $stamp = (Get-Item $copy).LastWriteTimeUtc
        Save-UagPreparedIni -Plan $plan -RunDir $run | Should -Be $script:Written
        (Get-Item $copy).LastWriteTimeUtc | Should -Be $stamp
        # The resume: no switch, a console with nothing to answer; the prepared INI and the copy are reused.
        Reset-Offer; Set-Console $true @()
        $again = Get-SamlPlan (New-PCtx @{ Interactive = $true; Resuming = $true; RunDir = $run }) 6>$null
        @($again.AllErrors) | Should -BeNullOrEmpty
        $again.Prepared.Reused | Should -BeTrue
        $script:TAsked | Should -Be 0
        Get-UagPlanIniPath -Plan $again | Should -Be $script:Written
        # 0.11.5: the record keeps the source and the detail, so the block of the resume has the form of the dry run, the copy as the value.
        $st.prepared.fills[0].source | Should -BeExactly '-RepairIdpMetadata'
        $st.prepared.fills[0].detail | Should -Match '^the INI points at idp\.xml; IdP '
        (Flat (Get-UagPreparedLines -Plans @($again))) | Should -Match ('reused from the run folder, nothing asked again\) From -RepairIdpMetadata: \[IDPExternalMetadata1\] metadataXmlFile ' + [regex]::Escape($copy) + ' \(the INI points at idp\.xml; IdP ')
        (Get-Item $copy).LastWriteTimeUtc | Should -Be $stamp
    }
}

Describe 'Import: the body about to be sent (cases a and b)' {
    BeforeAll {
        # The stats calls of an import with nothing to re-wrap (the backup reads the release for its
        # INI): the repair step adds one call to these, and only when the body needs it.
        Reset-Offer; Set-Console $false; $script:StatsText = $script:Stats
        $null = Invoke-Import -FileJson $script:LiveOff -LiveJson $script:LiveOff -Ctx (New-ImportCtx)
        $script:PlainStatsCalls = @($script:Calls | Where-Object { $_ -match '/monitor/stats$' }).Count
    }
    BeforeEach { Reset-Offer; Set-Console $false; $script:StatsText = $script:Stats }
    It 'case (a) with -RepairIdpMetadata: the body carries the re-wrapped copy, the XML is saved in the import folder, the read-back equals the body sent' {
        Reset-Offer $true
        $ctx = New-ImportCtx @{ AllowAdminSamlChange = $true }
        $r = Invoke-Import -FileJson $script:FileOn -LiveJson $script:LiveOff -Ctx $ctx
        $r.Status | Should -Be 'Imported' -Because "step $($r.Step): $($r.Detail)"
        $r.DiffCount | Should -Be 0 -Because 'the read-back is compared with the body sent'
        $script:PutBodies.Count | Should -Be 1
        $sentXml = Get-AggregateMetadataXml $script:PutBodies[0]
        $sent = Get-MetaFacts $sentXml
        $sent.Ca | Should -Be 'CA:FALSE'; $sent.Spki | Should -Be (Get-CertFacts $script:RsaCa).Spki
        [string]::Equals(($script:CaMeta -replace $script:StripRx, '$1'), ($sentXml -replace $script:StripRx, '$1'), [StringComparison]::Ordinal) | Should -BeTrue
        $saved = Join-Path $ctx.RunDir 'import' 'UAG1' 'uag1-adm.example.test-SAML-IdP-https-idp.example.test-SAAS-API-1.0-GET-metadata-idp.xml-20261118-120000-rewrapped.xml'
        @($r.Files) | Should -Contain $saved
        [IO.File]::ReadAllText($saved) | Should -BeExactly $sentXml -Because 'the saved XML is the document the body carries'
        $r.Detail | Should -Match "admin IdP '$([regex]::Escape($script:Entity))' metadata re-wrapped as CA:FALSE over the same public key \(-RepairIdpMetadata; saved as uag1-adm\.example\.test-SAML-IdP-.*-rewrapped\.xml\)"
        $script:IOut | Should -Match "re-wrapped \(-RepairIdpMetadata\): IdP '$([regex]::Escape($script:Entity))': 1 certificate value\(s\) re-wrapped as CA:FALSE over the same public key \(SPKI SHA-256 [0-9A-F]{16}\.\.\.\), valid until \d{4}-\d\d-\d\d \(the original until \d{4}-\d\d-\d\d\); the copy: uag1-adm\.example\.test-SAML-IdP-\S+-rewrapped\.xml\. The body carries the copy; the file being imported stays as it is"
        $script:IOut | Should -Match '\[note\] the re-wrapped copy is an interim measure'
        $script:IOut | Should -Match 'a second local admin session still opens after the admin SAML change' -Because 'the second-session proof stays as it is'
        @($script:Calls | Where-Object { $_ -match '/monitor/stats$' }).Count | Should -Be ($script:PlainStatsCalls + 1) -Because 'the release of the appliance is read once by the repair step, only when the body needs it'
    }
    It 'case (a) without consent: refused at the step admin-saml naming -RepairIdpMetadata, the appliance unchanged' {
        $ctx = New-ImportCtx @{ AllowAdminSamlChange = $true }
        $r = Invoke-Import -FileJson $script:FileOn -LiveJson $script:LiveOff -Ctx $ctx
        $r.Status | Should -Be 'FAILED'; $r.Step | Should -Be 'admin-saml'
        $r.Detail | Should -Match "step 'admin-saml': admin SAML change: the metadata of the admin IdP '$([regex]::Escape($script:Entity))' in the file carries a signing certificate marked CA:TRUE, which UAG 26\.06 to 26\.09\.0 drop \(UAG-14582; this appliance reports release 26\.09\.0\), so after this import the admin SAML login would fail while the local admin is off\. Pass -RepairIdpMetadata to send a copy re-wrapped as CA:FALSE over the same public key .* Appliance unchanged\."
        @($script:Calls | Where-Object { $_ -match '^(PUT|POST|DELETE)' }) | Should -BeNullOrEmpty
        @(Get-ChildItem (Join-Path $ctx.RunDir 'import' 'UAG1') -File -Filter '*rewrapped*') | Should -BeNullOrEmpty
        # Without -AllowAdminSamlChange the existing refusal comes first, as before.
        $r0 = Invoke-Import -FileJson $script:FileOn -LiveJson $script:LiveOff -Ctx (New-ImportCtx)
        $r0.Step | Should -Be 'admin-saml'; $r0.Detail | Should -Match 'Pass -AllowAdminSamlChange to accept it'
        $r0.Detail | Should -Not -Match 'RepairIdpMetadata'
    }
    It 'case (a) on a console: one question for the run; yes re-wraps this row and the next, no refuses both' {
        Set-Console $true @('yes')
        $r1 = Invoke-Import -FileJson $script:FileOn -LiveJson $script:LiveOff -Ctx (New-ImportCtx @{ AllowAdminSamlChange = $true })
        $r1.Status | Should -Be 'Imported' -Because $r1.Detail
        $script:IOut | Should -Match "The file of UAG1 carries, for the admin IdP '.*', metadata whose signing certificate is marked CA:TRUE \(this appliance reports release 26\.09\.0\)\."
        $script:IOut | Should -Match 're-wrapped \(yes at the re-wrap question of this run\)'
        $r2 = Invoke-Import -FileJson $script:FileOn -LiveJson $script:LiveOff -Ctx (New-ImportCtx @{ AllowAdminSamlChange = $true }) -Name 'UAG1B'
        $r2.Status | Should -Be 'Imported' -Because $r2.Detail
        $script:TAsked | Should -Be 1
        Reset-Offer; Set-Console $true @('no', 'yes')
        (Invoke-Import -FileJson $script:FileOn -LiveJson $script:LiveOff -Ctx (New-ImportCtx @{ AllowAdminSamlChange = $true })).Step | Should -Be 'admin-saml'
        (Invoke-Import -FileJson $script:FileOn -LiveJson $script:LiveOff -Ctx (New-ImportCtx @{ AllowAdminSamlChange = $true }) -Name 'UAG1B').Status | Should -Be 'FAILED'
        $script:TAsked | Should -Be 1
    }
    It 'asks nothing inside a cycle (NoIdpRepairQuestion): case (a) is refused on a console too' {
        Set-Console $true @('yes')
        $r = Invoke-Import -FileJson $script:FileOn -LiveJson $script:LiveOff -Ctx (New-ImportCtx @{ AllowAdminSamlChange = $true; NoIdpRepairQuestion = $true })
        $r.Status | Should -Be 'FAILED'; $r.Step | Should -Be 'admin-saml'
        $r.Detail | Should -Match 'Pass -RepairIdpMetadata'
        $script:TAsked | Should -Be 0
    }
    It 'case (b), the appliance holds the same certificate: re-wrapped with the switch, sent unchanged with a warning without it, never refused' {
        Reset-Offer $true
        $ctx = New-ImportCtx
        $r = Invoke-Import -FileJson $script:FileOn -LiveJson $script:FileOn -Ctx $ctx
        $r.Status | Should -Be 'Imported' -Because "step $($r.Step): $($r.Detail)"
        (Get-MetaFacts (Get-AggregateMetadataXml $script:PutBodies[0])).Ca | Should -Be 'CA:FALSE'
        $r.Detail | Should -Match 'metadata re-wrapped as CA:FALSE over the same public key \(-RepairIdpMetadata; saved as '
        @($r.Files | Where-Object { $_ -like '*-rewrapped.xml' }).Count | Should -Be 1
        Reset-Offer
        $r2 = Invoke-Import -FileJson $script:FileOn -LiveJson $script:FileOn -Ctx (New-ImportCtx)
        $r2.Status | Should -Be 'Imported' -Because "step $($r2.Step): $($r2.Detail)"
        Get-AggregateMetadataXml $script:PutBodies[0] | Should -BeExactly $script:CaMeta -Because 'the body goes as the file has it'
        $script:IOut | Should -Match "\[warn\] UAG1: the admin IdP '$([regex]::Escape($script:Entity))' keeps a signing certificate marked CA:TRUE\. The appliance holds the same one, so this import makes nothing worse, but UAG 26\.06 to 26\.09\.0 drop it \(UAG-14582; this appliance reports release 26\.09\.0\) and the admin SAML login fails with it\. -RepairIdpMetadata sends a copy re-wrapped as CA:FALSE over the same public key"
        $r2.Detail | Should -Match "admin IdP '.*' metadata sent with its CA:TRUE signing certificate, as the appliance holds it \(UAG-14582; no -RepairIdpMetadata\)"
        @($r2.Files | Where-Object { $_ -like '*-rewrapped.xml' }) | Should -BeNullOrEmpty
        # On a console without the switch: the one question; yes re-wraps.
        Set-Console $true @('yes')
        $r3 = Invoke-Import -FileJson $script:FileOn -LiveJson $script:FileOn -Ctx (New-ImportCtx)
        $r3.Status | Should -Be 'Imported' -Because $r3.Detail
        $script:TAsked | Should -Be 1
        (Get-MetaFacts (Get-AggregateMetadataXml $script:PutBodies[0])).Ca | Should -Be 'CA:FALSE'
    }
    It 'does nothing on an appliance before 26.06, takes a release it cannot read as affected, and keeps a byte-order mark of the metadata' {
        Reset-Offer $true
        $script:StatsText = $script:Stats.Replace('<uagVersion>26.09.0</uagVersion>', '<uagVersion>25.03.1</uagVersion>')
        $script:StatsText | Should -Match '25\.03\.1'
        $r = Invoke-Import -FileJson $script:FileOn -LiveJson $script:FileOn -Ctx (New-ImportCtx)
        $r.Status | Should -Be 'Imported' -Because $r.Detail
        Get-AggregateMetadataXml $script:PutBodies[0] | Should -BeExactly $script:CaMeta
        $script:IOut | Should -Not -Match 're-wrapped|CA:TRUE'
        $r.Detail | Should -Not -Match 're-wrapped|CA:TRUE'
        $script:StatsText = 'FAIL'
        $r2 = Invoke-Import -FileJson $script:FileOn -LiveJson $script:LiveOff -Ctx (New-ImportCtx @{ AllowAdminSamlChange = $true })
        $r2.Status | Should -Be 'Imported' -Because $r2.Detail
        (Get-MetaFacts (Get-AggregateMetadataXml $script:PutBodies[0])).Ca | Should -Be 'CA:FALSE'
        Reset-Offer
        (Invoke-Import -FileJson $script:FileOn -LiveJson $script:LiveOff -Ctx (New-ImportCtx @{ AllowAdminSamlChange = $true })).Detail | Should -Match 'the release of this appliance could not be read and is taken as one of 26\.06 to 26\.09\.0'
        Reset-Offer $true; $script:StatsText = $script:Stats
        $bomFile = New-Aggregate -SamlOn $true -MetadataXml $script:CaMeta -Bom
        $r3 = Invoke-Import -FileJson $bomFile -LiveJson $bomFile -Ctx (New-ImportCtx)
        $r3.Status | Should -Be 'Imported' -Because $r3.Detail
        $sentBytes = [Convert]::FromBase64String([string]($script:PutBodies[0] | ConvertFrom-Json -Depth 100).idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[0].metadata)
        @($sentBytes[0..2]) | Should -Be @(0xEF, 0xBB, 0xBF)
    }
    It 'does nothing on an appliance of 26.09.1 or later (0.11.17): case (a) without consent is imported with the metadata as it is' {
        foreach ($v in '26.09.1', '26.12.0') {
            Reset-Offer; Set-Console $false
            $script:StatsText = $script:Stats.Replace('<uagVersion>26.09.0</uagVersion>', "<uagVersion>$v</uagVersion>")
            $script:StatsText | Should -Match ([regex]::Escape($v))
            $r = Invoke-Import -FileJson $script:FileOn -LiveJson $script:LiveOff -Ctx (New-ImportCtx @{ AllowAdminSamlChange = $true })
            $r.Status | Should -Be 'Imported' -Because $r.Detail
            Get-AggregateMetadataXml $script:PutBodies[0] | Should -BeExactly $script:CaMeta
            $r.Detail | Should -Not -Match 're-wrapped|RepairIdpMetadata'
        }
        # 26.09.0 without consent: still refused at admin-saml.
        $script:StatsText = $script:Stats
        (Invoke-Import -FileJson $script:FileOn -LiveJson $script:LiveOff -Ctx (New-ImportCtx @{ AllowAdminSamlChange = $true })).Status | Should -Not -Be 'Imported'
    }
    It 'leaves alone a body without admin SAML, a leaf certificate, and the copy the appliance keeps (KeepLive): no stats call, no line' {
        Reset-Offer $true
        $leafMeta = New-TestMetadata -Signing $script:RsaLeaf -Declaration
        $cases = @(
            @{ File = (New-Aggregate -SamlOn $false -MetadataXml $script:CaMeta); Live = (New-Aggregate -SamlOn $false -MetadataXml $script:CaMeta) }
            @{ File = (New-Aggregate -SamlOn $true -MetadataXml $leafMeta); Live = (New-Aggregate -SamlOn $true -MetadataXml $leafMeta) }
        )
        foreach ($c in $cases) {
            $r = Invoke-Import -FileJson $c.File -LiveJson $c.Live -Ctx (New-ImportCtx)
            $r.Status | Should -Be 'Imported' -Because $r.Detail
            @($script:Calls | Where-Object { $_ -match '/monitor/stats$' }).Count | Should -Be $script:PlainStatsCalls -Because 'the repair step reads no release when the body needs nothing'
            $script:IOut | Should -Not -Match 're-wrapped'
        }
        # The file CA:TRUE, the appliance a repaired copy of the same key: the body keeps the appliance's copy (0.8.17), nothing is re-wrapped.
        $fixed = (Repair-UagIdpMetadataText -Text $script:CaMeta).Text
        $r = Invoke-Import -FileJson $script:FileOn -LiveJson (New-Aggregate -SamlOn $true -MetadataXml $fixed) -Ctx (New-ImportCtx)
        $r.Status | Should -Be 'Imported' -Because $r.Detail
        Get-AggregateMetadataXml $script:PutBodies[0] | Should -BeExactly $fixed
        $r.Detail | Should -Match 'metadata kept as the appliance holds it'
        @($script:Calls | Where-Object { $_ -match '/monitor/stats$' }).Count | Should -Be $script:PlainStatsCalls
    }
    It 'says at validation what a file carries, and in the -TestConnection preview which case applies' {
        $on = $script:FileOn | ConvertFrom-Json -Depth 100
        Get-UagImportIdpRepairFileNote -Settings $on | Should -Match "^the file turns admin SAML on and its metadata for the admin IdP '.*' carries a signing certificate marked CA:TRUE; UAG 26\.06 to 26\.09\.0 drop it \(UAG-14582\)\. On an appliance of such a release an import which changes the admin SAML login is refused without -RepairIdpMetadata, and an import into an appliance holding the same certificate goes on with a warning; on a console the apply asks once$"
        Get-UagImportIdpRepairFileNote -Settings ($script:LiveOff | ConvertFrom-Json -Depth 100) | Should -Be ''
        Reset-Offer $true
        Get-UagImportIdpRepairFileNote -Settings $on | Should -Match 'On an appliance of such a release the body carries a copy re-wrapped as CA:FALSE over the same public key \(-RepairIdpMetadata\)$'
        Reset-Offer
        $auth = [pscustomobject]@{ Mode = 'Basic'; BaseUri = 'https://uag1-adm.example.test:9443'; Headers = @{ Authorization = 'Basic eDp5' }; SkipCertificateCheck = $false; Token = ''; Credential = $null; User = 'admin'; TimeoutSec = 30; Logins = 0 }
        $liveOff = $script:LiveOff | ConvertFrom-Json -Depth 100
        $planA = Get-UagAdminIdpMetadataPlan -FileSettings $on -LiveSettings $liveOff
        Get-UagImportIdpRepairPreview -FileSettings $on -SamlPlan $planA -Auth $auth -AllowAdminSamlChange $false | Should -Match 'this appliance reports release 26\.09\.0\. Case \(a\), the import changes the admin SAML login: refused without -AllowAdminSamlChange, and with it the import also needs -RepairIdpMetadata \(on a console the apply asks once\)$'
        Get-UagImportIdpRepairPreview -FileSettings $on -SamlPlan $planA -Auth $auth -AllowAdminSamlChange $true | Should -Match 'Case \(a\), the import changes the admin SAML login: refused without -RepairIdpMetadata \(on a console the apply asks once\)$'
        $planB = Get-UagAdminIdpMetadataPlan -FileSettings $on -LiveSettings $on
        Get-UagImportIdpRepairPreview -FileSettings $on -SamlPlan $planB -Auth $auth -AllowAdminSamlChange $false | Should -Match 'Case \(b\), the appliance holds the same certificate: without -RepairIdpMetadata the import goes on unchanged with a warning \(on a console the apply asks once\)$'
        Reset-Offer $true
        Get-UagImportIdpRepairPreview -FileSettings $on -SamlPlan $planA -Auth $auth -AllowAdminSamlChange $true | Should -Match 'Case \(a\), the import changes the admin SAML login: with -RepairIdpMetadata the body carries a copy re-wrapped'
        Get-UagImportIdpRepairPreview -FileSettings $on -SamlPlan $planB -Auth $auth -AllowAdminSamlChange $false | Should -Match 'Case \(b\), the appliance holds the same certificate: with -RepairIdpMetadata the body carries a copy re-wrapped'
        $script:StatsText = $script:Stats.Replace('<uagVersion>26.09.0</uagVersion>', '<uagVersion>25.03.1</uagVersion>')
        Get-UagImportIdpRepairPreview -FileSettings $on -SamlPlan $planA -Auth $auth -AllowAdminSamlChange $true | Should -Be ''
    }
}

Describe 'Cycle: the early stop of a row whose import would need the switch' {
    BeforeAll {
        $script:Good = Get-FixturePath 'ini/good-twonic.ini'
        $script:Touched = [System.Collections.Generic.List[string]]::new()
        function Invoke-UagInPlaceRename { param($Plan, [hashtable]$Context) $script:Touched.Add('rename'); throw 'no rename in these tests' }
        function Invoke-UagInPlaceShutdown { param($Plan, [hashtable]$Context, $OldIdentity) $script:Touched.Add('shutdown'); return [pscustomobject]@{ Ok = $false; Rows = @() } }
        function New-CRow { return [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'good-twonic.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = ''; VmName = 'UAG1-OLDVM' } }
        function New-CPlan([string]$Ini = $script:Good) { return (Get-UagDeployPlan -Row (New-CRow) -IniPath $Ini -DeployDir $script:Pkg -PackageRelease '26.09') }
        # A run folder with the export of UAG1 done: -ExportJson is the aggregate the export saved.
        function New-CRun($Row, [string]$ExportJson) {
            $run = Join-Path $script:Work ("crun-" + [guid]::NewGuid().ToString('n'))
            $dir = Join-Path (Join-Path $run 'export') 'UAG1'
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $null = New-Item -ItemType Directory -Path $dir -Force
            $json = Join-Path $dir 'old1.example.test-settings-20261118-120000.json'
            [IO.File]::WriteAllText($json, $ExportJson)
            $null = Write-UagState -RunDir $run -Row $Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub' -Files @($json)
            return $run
        }
        function New-CCtx([string]$Run, [hashtable]$Over = @{}) {
            $c = @{ RunDir = $Run; VcCred = $null; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false
                    InPlace = $true; BootTimeoutMinutes = 1; ImportAfterDeploy = $true; AllowAdminSamlChange = $true }
            foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
            return $c
        }
        function Invoke-C($Plan, [hashtable]$Ctx) {
            $script:Touched.Clear()
            $all = @(. { Invoke-UagCycleRow -Plan $Plan -Context $Ctx -Resuming $false -Stage Shutdown } 6>&1 3>&1)
            $isRow = { param($o) return ($o -isnot [string] -and $null -ne $o.PSObject.Properties['Step'] -and $null -ne $o.PSObject.Properties['Result']) }
            $script:COut = Flat @($all | Where-Object { -not (& $isRow $_) } | ForEach-Object { "$_" })
            return @($all | Where-Object { & $isRow $_ } | ForEach-Object { "$($_.Step):$($_.Result)" })
        }
    }
    BeforeEach { Reset-Offer; Set-Console $false }
    It 'refuses the row right after its export: step deploy failed, nothing renamed or shut down, -RepairIdpMetadata named for a -Resume' {
        $plan = New-CPlan
        $run = New-CRun $plan.Row $script:FileOn
        Get-UagCycleIdpRepairConflict -RunDir $run -Name 'UAG1' -Plan $plan | Should -Match ("^the export of UAG1 has admin SAML on, its metadata for the admin IdP '$([regex]::Escape($script:Entity))' carries a signing certificate marked CA:TRUE, and the INI of its replacement 'UAG1' leaves admin SAML off: the import \(-ImportAfterDeploy, -AllowAdminSamlChange\) would turn admin SAML on on the replacement with a certificate UAG 26\.06 to 26\.09\.0 drop \(UAG-14582; the OVA is release 26\.09\.0\)" +
            '.* Refused here, before anything is changed: nothing is renamed, shut down or deployed for this row\. Give -RepairIdpMetadata on a -Resume of this run')
        (Invoke-C $plan (New-CCtx $run)) | Should -Be @('deploy:failed')
        $script:Touched.Count | Should -Be 0 -Because 'nothing is renamed or shut down'
        $script:COut | Should -Match '\[FAILED\] UAG1: the export of UAG1 has admin SAML on, its metadata .* Give -RepairIdpMetadata on a -Resume of this run'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Be 'failed'; $st.steps.export.result | Should -Be 'ok'
        $st.steps.deploy.result | Should -Be 'failed'
        $st.steps.PSObject.Properties['shutdown'] | Should -BeNullOrEmpty
        Get-UagCycleRowOutcome -State $st | Should -Be 'failed'
        (Get-Content (Join-Path $run 'run.log') -Raw) | Should -Match 'cycle UAG1 idp-metadata-conflict the export of UAG1 has admin SAML on'
        # A console changes nothing: no question is asked in the middle of a cycle.
        Set-Console $true @('yes')
        (Invoke-C $plan (New-CCtx $run)) | Should -Be @('deploy:failed')
        $script:TAsked | Should -Be 0
    }
    It 'goes on to the shutdown with the switch, with a yes earlier in this run, and where the condition does not hold' {
        $plan = New-CPlan
        Reset-Offer $true
        $null = Invoke-C $plan (New-CCtx (New-CRun $plan.Row $script:FileOn))
        $script:Touched | Should -Contain 'shutdown' -Because '-RepairIdpMetadata is the consent'
        Reset-Offer; $script:UagIdpRepair['Answer'] = $true
        $null = Invoke-C $plan (New-CCtx (New-CRun $plan.Row $script:FileOn))
        $script:Touched | Should -Contain 'shutdown' -Because 'a yes at the question of the plan phase holds for the run'
        Reset-Offer
        # Without -ImportAfterDeploy nothing is imported.
        $null = Invoke-C $plan (New-CCtx (New-CRun $plan.Row $script:FileOn) @{ ImportAfterDeploy = $false })
        $script:Touched | Should -Contain 'shutdown'
        # The export has admin SAML off, or leaf metadata: the import needs no switch.
        $null = Invoke-C $plan (New-CCtx (New-CRun $plan.Row $script:LiveOff))
        $script:Touched | Should -Contain 'shutdown'
        $null = Invoke-C $plan (New-CCtx (New-CRun $plan.Row (New-Aggregate -SamlOn $true -MetadataXml (New-TestMetadata -Signing $script:RsaLeaf))))
        $script:Touched | Should -Contain 'shutdown'
        # An OVA before 26.06 keeps the certificate.
        $oldIni = Join-Path $script:IniDir 'cycle-old.ini'
        [IO.File]::WriteAllText($oldIni, ([IO.File]::ReadAllText($script:Good)).Replace('euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova', 'euc-unified-access-gateway-25.03.0.0-1_OVF10.ova'))
        $oldPlan = Get-UagDeployPlan -Row (New-CRow) -IniPath $oldIni -DeployDir $script:Pkg
        Get-UagCycleIdpRepairConflict -RunDir (New-CRun $oldPlan.Row $script:FileOn) -Name 'UAG1' -Plan $oldPlan | Should -Be ''
        # 0.11.17: an OVA of 26.09.1 takes the certificate, so its import needs no switch either.
        $fixedIni = Join-Path $script:IniDir 'cycle-fixed.ini'
        [IO.File]::WriteAllText($fixedIni, ([IO.File]::ReadAllText($script:Good)).Replace('euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova', 'euc-unified-access-gateway-26.09.1.0-1_OVF10.ova'))
        $fixedPlan = Get-UagDeployPlan -Row (New-CRow) -IniPath $fixedIni -DeployDir $script:Pkg
        Get-UagCycleIdpRepairConflict -RunDir (New-CRun $fixedPlan.Row $script:FileOn) -Name 'UAG1' -Plan $fixedPlan | Should -Be ''
        Get-UagCycleIdpRepairConflict -RunDir (New-CRun $plan.Row $script:FileOn) -Name 'UAG1' -Plan $plan | Should -Not -Be '' -Because 'an OVA of 26.09.0 still needs the switch'
        # An INI turning admin SAML on is judged in the plan, not here.
        Reset-Offer $true
        $samlPlan = Get-UagDeployPlan -Row (New-CRow) -IniPath $script:SamlIni -DeployDir $script:Pkg -PackageRelease '26.09' -PrepareContext (New-PCtx)
        Reset-Offer
        Get-UagCycleIdpRepairConflict -RunDir (New-CRun $samlPlan.Row $script:FileOn) -Name 'UAG1' -Plan $samlPlan | Should -Be ''
        # An export which cannot be read leaves the decision to the import.
        Get-UagCycleIdpRepairConflict -RunDir (New-CRun $plan.Row '{ not json') -Name 'UAG1' -Plan $plan | Should -Be ''
    }
    It 'leaves the refusal of the admin SAML guard as it was without -AllowAdminSamlChange' {
        $plan = New-CPlan
        $run = New-CRun $plan.Row $script:FileOn
        (Invoke-C $plan (New-CCtx $run @{ AllowAdminSamlChange = $false })) | Should -Be @('deploy:failed')
        $script:COut | Should -Match 'which the admin SAML guard refuses without -AllowAdminSamlChange'
        $script:COut | Should -Not -Match 'RepairIdpMetadata'
    }
}

Describe 'Export: a re-wrapped copy next to each exported IdP metadata XML' {
    BeforeAll {
        function New-ExportOutput([string]$Name, [string]$MetadataXml, [switch]$NoXml, [switch]$Warned) {
            # The row result of an export with one IdP metadata XML (and one of the appliance's own, never touched).
            $dir = Join-Path $script:Work ("xrun-" + [guid]::NewGuid().ToString('n')) 'export' $Name; $null = New-Item -ItemType Directory -Path $dir -Force
            $files = [System.Collections.Generic.List[string]]::new()
            $json = Join-Path $dir "$Name.example.test-settings-20261118-120000.json"; [IO.File]::WriteAllText($json, '{}'); $files.Add($json)
            if (-not $NoXml) {
                $idp = Join-Path $dir "$Name.example.test-SAML-IdP-https-idp.example.test-meta-20261118-120000.xml"
                [IO.File]::WriteAllText($idp, $MetadataXml, [Text.UTF8Encoding]::new($false)); $files.Add($idp)
                $own = Join-Path $dir "$Name.example.test-SAML-UagIdP-idp-metadata-20261118-120000.xml"
                [IO.File]::WriteAllText($own, (New-TestMetadata -Signing $script:RsaCa -EntityId 'https://uag.example.test/own'), [Text.UTF8Encoding]::new($false)); $files.Add($own)
            }
            $lines = @('authenticated (JWT)')
            if ($Warned) { $lines += '[warn] IdP:https://idp.example.test/meta signing certificate is CA:TRUE (UAG-14582): the admin SAML provider drops it' }
            return [pscustomobject]@{ Name = $Name; Status = 'OK'; Files = @($files); Lines = @($lines) }
        }
    }
    BeforeEach { Reset-Offer; Set-Console $false }
    It 'writes a -rewrapped.xml copy next to each IdP metadata XML holding a CA:TRUE signing certificate, one line per file, the originals untouched' {
        Reset-Offer $true
        $a = New-ExportOutput -Name 'uaga' -MetadataXml $script:CaMeta -Warned
        $b = New-ExportOutput -Name 'uagb' -MetadataXml (New-TestMetadata -Signing $script:RsaLeaf)
        $c = New-ExportOutput -Name 'uagc' -MetadataXml (New-TestMetadata -Signing $script:EcCa) -Warned
        $failed = [pscustomobject]@{ Name = 'uagd'; Status = 'FAILED'; Files = @(); Lines = @('[FAILED] x') }
        $hashes = @{}; foreach ($f in @($a.Files) + @($c.Files)) { $hashes[$f] = Get-FileSha $f }
        $out = . { $script:Copies = Invoke-UagExportIdpRepair -Outputs @($a, $b, $c, $failed) -NoSamlMetadata $false } 6>&1 | ForEach-Object { "$_" }
        @($script:Copies.Keys | Sort-Object) | Should -Be @('uaga', 'uagc')
        foreach ($o in $a, $c) {
            $src = @($o.Files | Where-Object { $_ -match '-SAML-IdP-' })[0]
            $copy = $src -replace '\.xml$', '-rewrapped.xml'
            @($script:Copies[$o.Name]) | Should -Be @($copy)
            (Get-MetaFacts ([IO.File]::ReadAllText($copy))).Ca | Should -Be 'CA:FALSE'
            (Get-MetaFacts ([IO.File]::ReadAllText($copy))).Spki | Should -Be (Get-MetaFacts ([IO.File]::ReadAllText($src))).Spki
            @(Get-ChildItem (Split-Path -Parent $src) -File -Filter '*rewrapped*').Count | Should -Be 1 -Because 'the metadata of the appliance itself (UagIdP) gets no copy'
        }
        foreach ($f in $hashes.Keys) { Get-FileSha $f | Should -Be $hashes[$f] -Because 'an exported file is never written' }
        $flat = Flat $out
        $flat | Should -Match "re-wrapped \(-RepairIdpMetadata\), uaga: IdP '$([regex]::Escape($script:Entity))': 1 certificate value\(s\) re-wrapped as CA:FALSE over the same public key \(SPKI SHA-256 [0-9A-F]{16}\.\.\.\), valid until \d{4}-\d\d-\d\d \(the original until \d{4}-\d\d-\d\d\); the copy: uaga\.example\.test-SAML-IdP-https-idp\.example\.test-meta-20261118-120000-rewrapped\.xml"
        $flat | Should -Match 're-wrapped \(-RepairIdpMetadata\), uagc: '
        ([regex]::Matches($flat, 're-wrapped \(-RepairIdpMetadata\), ')).Count | Should -Be 2
        ([regex]::Matches($flat, 'interim measure')).Count | Should -Be 1 -Because 'the note is printed once per run'
        $flat | Should -Match 'The exported files stay as the appliances hold them\.'
        $script:TAsked | Should -Be 0
        # Handed in again (a resume): a copy already there is kept, nothing is written and nothing printed.
        $copyA = @($script:Copies['uaga'])[0]; $stamp = (Get-Item $copyA).LastWriteTimeUtc
        $again = . { $script:Copies2 = Invoke-UagExportIdpRepair -Outputs @($a, $c) -NoSamlMetadata $false } 6>&1 | ForEach-Object { "$_" }
        $script:Copies2.Count | Should -Be 0
        (Flat $again) | Should -Be ''
        (Get-Item $copyA).LastWriteTimeUtc | Should -Be $stamp
    }
    It 'without consent writes nothing and names -RepairIdpMetadata in one line; on a console it asks once for the whole run' {
        $a = New-ExportOutput -Name 'uaga' -MetadataXml $script:CaMeta -Warned
        $c = New-ExportOutput -Name 'uagc' -MetadataXml $script:CaMeta -Warned
        $out = . { $script:Copies = Invoke-UagExportIdpRepair -Outputs @($a, $c) -NoSamlMetadata $false } 6>&1 | ForEach-Object { "$_" }
        $script:Copies.Count | Should -Be 0
        (Flat $out) | Should -Be '[note] 2 exported IdP metadata document(s) carry a signing certificate marked CA:TRUE (UAG-14582; uaga, uagc): -RepairIdpMetadata writes a copy re-wrapped as CA:FALSE over the same public key next to each (<name>-rewrapped.xml); the exported files stay as they are.'
        @(Get-ChildItem (Split-Path -Parent (Split-Path -Parent $a.Files[0])) -Recurse -File -Filter '*rewrapped*') | Should -BeNullOrEmpty
        Set-Console $true @('yes')
        $out2 = . { $script:Copies = Invoke-UagExportIdpRepair -Outputs @($a, $c) -NoSamlMetadata $false } 6>&1 | ForEach-Object { "$_" }
        $script:Copies.Count | Should -Be 2
        $script:TAsked | Should -Be 1
        (Flat $out2) | Should -Match '2 exported IdP metadata document\(s\) carry a signing certificate marked CA:TRUE \(uaga, uagc\)\.'
        (Flat $out2) | Should -Match 're-wrapped \(yes at the re-wrap question of this run\), uaga: '
        Reset-Offer; Set-Console $true @('no')
        (. { Invoke-UagExportIdpRepair -Outputs @((New-ExportOutput -Name 'uage' -MetadataXml $script:CaMeta -Warned)) -NoSamlMetadata $false } 6>$null).Count | Should -Be 0
    }
    It 'says in one line when no metadata XML was saved (-NoSamlMetadata), asks nothing then, and prints nothing when nothing is found' {
        Set-Console $true @('yes')
        $bare = New-ExportOutput -Name 'uagn' -NoXml -Warned
        $out = . { $script:Copies = Invoke-UagExportIdpRepair -Outputs @($bare) -NoSamlMetadata $true } 6>&1 | ForEach-Object { "$_" }
        $script:Copies.Count | Should -Be 0
        (Flat $out) | Should -Be '[note] no IdP metadata XML was saved for uagn (-NoSamlMetadata), so no re-wrapped copy is written for the CA:TRUE signing certificate; export without -NoSamlMetadata and with -RepairIdpMetadata to get one.'
        $script:TAsked | Should -Be 0
        $quiet = . { $null = Invoke-UagExportIdpRepair -Outputs @((New-ExportOutput -Name 'uagq' -MetadataXml (New-TestMetadata -Signing $script:RsaLeaf))) -NoSamlMetadata $false } 6>&1 | ForEach-Object { "$_" }
        (Flat $quiet) | Should -Be ''
    }
}

Describe 'The switch: the parameter, the resume table and the help' {
    It 'is a parameter right after -AllowAdminSamlChange and comes back on a resume of Export, Import, Deploy and Cycle, never of Verify' {
        $t = $null; $e = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$t, [ref]$e)
        $names = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        $names[[array]::IndexOf($names, 'AllowAdminSamlChange') + 1] | Should -Be 'RepairIdpMetadata'
        $rec = [pscustomobject]@{ RepairIdpMetadata = $true }
        foreach ($m in 'Export', 'Import', 'Deploy', 'Cycle') {
            $r = @(Get-UagResumeRestore -Mode $m -Recorded $rec)
            @($r | ForEach-Object Name) | Should -Be @('RepairIdpMetadata')
            $r[0].Value | Should -BeOfType [System.Management.Automation.SwitchParameter]
            $r[0].Shown | Should -Be '-RepairIdpMetadata'
        }
        @(Get-UagResumeRestore -Mode Verify -Recorded $rec) | Should -BeNullOrEmpty
        @(Get-UagResumeRestore -Mode Cycle -Recorded ([pscustomobject]@{ RepairIdpMetadata = $false })) | Should -BeNullOrEmpty
        @(Get-UagResumeRestore -Mode Cycle -Recorded $rec -Bound @('RepairIdpMetadata')) | Should -BeNullOrEmpty -Because 'given again on the resume'
    }
    It 'is explained in -Help: the parameter entry and the IMPORT and DEPLOY pages, no line wider than 78' {
        $h = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help'
        $h.ExitCode | Should -Be 0
        @($h.Lines | Where-Object { $_.Length -gt 78 }) | Should -BeNullOrEmpty
        $f = Flat $h.Lines
        $f | Should -Match '-RepairIdpMetadata Export, Import, Deploy and Cycle: re-wrap an IdP signing certificate marked CA:TRUE as CA:FALSE over the same public key \(UAG-14582'
        $f | Should -Match 'IdP metadata repair \(UAG-14582\): UAG 26\.06 to 26\.09\.0 drop an IdP signing certificate marked CA:TRUE from the admin SAML provider, and the admin SAML login then fails while the local admin is off \(26\.09\.1 takes it\)\. When the body about to be sent turns admin SAML on'
        $f | Should -Match 'the dry run stops on the row unless -RepairIdpMetadata is given, or the whole word yes is typed at one question per run on a console'
        $f | Should -Match 'deploy/<Name>/<file name>-rewrapped\.xml in the run folder: computed in the dry run, written with -Apply only'
    }
}

Describe 'UAG-Automated-Deploy.ps1 end to end with the repair offer (stub appliances, no network)' {
    BeforeAll {
        # The stub prelude of the end-to-end tests, taken from their file so the two stay one.
        $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
        $open = "`$script:Prelude = @'"
        $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
        $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
        $agg1 = $script:Full
        $a5 = $agg1 | ConvertFrom-Json -Depth 100
        $a5.systemSettings.uagName = 'UAG5'; $a5.generalSettings.ip0 = '192.0.2.50'; $a5.generalSettings.ip1 = '198.51.100.50'
        $a6 = $agg1 | ConvertFrom-Json -Depth 100
        $a6.systemSettings.uagName = 'UAG6'; $a6.generalSettings.ip0 = '192.0.2.60'; $a6.generalSettings.ip1 = '198.51.100.60'
        $a6.adminSAMLSettings.enable = $true; $a6.adminSAMLSettings.entityId = $script:Entity
        $script:Agg5 = $a5 | ConvertTo-Json -Depth 100; $script:Agg6 = $a6 | ConvertTo-Json -Depth 100
        # UAG5's file for the import: admin SAML turned on (case a); the appliance has it off.
        $a5on = $script:Agg5 | ConvertFrom-Json -Depth 100
        $a5on.adminSAMLSettings.enable = $true; $a5on.adminSAMLSettings.entityId = $script:Entity
        $script:Agg5On = $a5on | ConvertTo-Json -Depth 100
        $live = @{ uag1 = $agg1; sys1 = $script:Sys; sp1 = (Get-FixtureText 'xml/sp-metadata-list.json'); stats1 = (Get-FixtureText 'xml/stats-running-four.xml')
                   chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem')); stats4 = (Get-FixtureText 'xml/stats-running-four.xml'); radius = (Get-FixtureText 'json/authmethod-radius.json')
                   agg5 = $script:Agg5; agg6 = $script:Agg6; agg6new = $agg1 }
        $liveText = ($live.Keys | ForEach-Object { "$_ = @'`n$($live[$_])`n'@" }) -join '; '
        $pwd = '$root = ConvertTo-SecureString "Root1234!" -AsPlainText -Force; $admin = ConvertTo-SecureString "Sup3rSecretPw!" -AsPlainText -Force; $vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force))'
        $script:Prelude = $pre.Replace("`$global:Live = @{}", "`$global:Live = @{ $liveText }") + "`n`$global:FakePkg = '$($script:Pkg)'`n" + $pwd + "`n"
        [IO.File]::WriteAllText((Join-Path $script:Work 'exp.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,Order`nuag1-adm.example.test,UAG1,Prod,9443,,Y,1`nuag6-adm.example.test,UAG6,Prod,9443,,Y,2`nuag2-adm.example.test,UAG2,Prod,9443,,Y,3`n")
        [IO.File]::WriteAllText((Join-Path $script:Work 'dep.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,saml.ini,Y`n")
        $script:DArgs = "-IniFolder '$($script:IniDir)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1"
        $script:E2eStrip = $script:StripRx
    }
    It 'Export with -RepairIdpMetadata writes the copies and lists them in the state; the resume takes the switch back; without it one line names the switch' {
        $out = Join-Path $script:Work 'out-exp'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$($script:Work)/exp.csv' -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1 -RepairIdpMetadata" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because 'UAG2 answers a redirect; the two other appliances export'
        $flat = Flat $r.Lines
        $flat | Should -Match '\[note\] -RepairIdpMetadata: an IdP signing certificate marked CA:TRUE is re-wrapped as CA:FALSE over the same public key, in a copy kept in the run folder \(UAG-14582\)'
        $flat | Should -Match '\[warn\] IdP:\S+ signing certificate is CA:TRUE \(UAG-14582\)' -Because 'the warning of the export stays'
        ([regex]::Matches($flat, 're-wrapped \(-RepairIdpMetadata\), UAG[16]: IdP ')).Count | Should -Be 2
        ([regex]::Matches($flat, 'interim measure')).Count | Should -Be 1
        $run = (Get-ChildItem (Join-Path $out 'runs'))[0].FullName
        (Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).parameters.RepairIdpMetadata | Should -BeTrue
        foreach ($n in 'UAG1', 'UAG6') {
            $dir = Join-Path $run 'export' $n
            $src = @(Get-ChildItem $dir -File | Where-Object { $_.Name -match '-SAML-IdP-.+\.xml$' -and $_.Name -notmatch '-rewrapped\.xml$' })
            $src.Count | Should -Be 1
            $copy = $src[0].FullName -replace '\.xml$', '-rewrapped.xml'
            Test-Path -LiteralPath $copy -PathType Leaf | Should -BeTrue
            $before = [IO.File]::ReadAllText($src[0].FullName); $after = [IO.File]::ReadAllText($copy)
            [string]::Equals(($before -replace $script:E2eStrip, '$1'), ($after -replace $script:E2eStrip, '$1'), [StringComparison]::Ordinal) | Should -BeTrue
            (Get-MetaFacts $before).Ca | Should -Be 'CA:TRUE' -Because 'the exported document stays as the appliance holds it'
            (Get-MetaFacts $after).Ca | Should -Be 'CA:FALSE'
            (Get-MetaFacts $after).Spki | Should -Be (Get-MetaFacts $before).Spki
            $st = Get-Content (Join-Path $run 'state' "$n.json") -Raw | ConvertFrom-Json
            $st.state | Should -Be 'exported'; @($st.steps.export.files) | Should -Contain $copy
            @(Get-ChildItem $dir -File -Filter '*rewrapped*').Count | Should -Be 1
        }
        (Import-Csv (Join-Path $run 'results.csv') | Where-Object Name -eq 'UAG1').Evidence | Should -Match '-rewrapped\.xml'
        (Get-Content (Join-Path $run 'run.log') -Raw) | Should -Match 'export UAG1 IdP metadata re-wrapped \(UAG-14582\): \S+-rewrapped\.xml'
        # The resume: the switch comes back from the manifest.
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Credential `$global:Cred" -WorkingDirectory $script:Work
        (Flat $r2.Lines) | Should -Match '\[resume\] from the run, not given again: .*-RepairIdpMetadata'
        (Flat $r2.Lines) | Should -Match '\[note\] -RepairIdpMetadata: an IdP signing certificate marked CA:TRUE is re-wrapped'
        # Without the switch and with nobody to ask: the warning, one line naming the switch, no copy, the same exit code.
        $out2 = Join-Path $script:Work 'out-exp2'
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$($script:Work)/exp.csv' -OutputRoot '$out2' -Credential `$global:Cred -ThrottleLimit 1" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1
        (Flat $r3.Lines) | Should -Match '\[note\] 2 exported IdP metadata document\(s\) carry a signing certificate marked CA:TRUE \(UAG-14582; UAG1, UAG6\): -RepairIdpMetadata writes a copy re-wrapped as CA:FALSE over the same public key next to each'
        @(Get-ChildItem (Join-Path $out2 'runs') -Recurse -File -Filter '*rewrapped*') | Should -BeNullOrEmpty
        $run3 = (Get-ChildItem (Join-Path $out2 'runs'))[0].FullName
        (Get-Content (Join-Path $run3 'manifest.json') -Raw | ConvertFrom-Json).parameters.RepairIdpMetadata | Should -BeFalse
        # A resume given the switch writes the copies of the rows it skips, from their files of record; a second resume writes nothing more.
        $r4 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run3' -Credential `$global:Cred -RepairIdpMetadata" -WorkingDirectory $script:Work
        $flat4 = Flat $r4.Lines
        $flat4 | Should -Match '\[resume\] UAG1: exported earlier in this run, files present; skipped'
        ([regex]::Matches($flat4, 're-wrapped \(-RepairIdpMetadata\), UAG[16]: IdP ')).Count | Should -Be 2
        $made = @(Get-ChildItem $run3 -Recurse -File -Filter '*-rewrapped.xml')
        $made.Count | Should -Be 2
        foreach ($n in 'UAG1', 'UAG6') {
            $st = Get-Content (Join-Path $run3 'state' "$n.json") -Raw | ConvertFrom-Json
            $st.state | Should -Be 'exported'; $st.steps.export.result | Should -Be 'ok'
            @($st.steps.export.files | Where-Object { $_ -like '*-rewrapped.xml' }).Count | Should -Be 1
        }
        $stamps = @($made | ForEach-Object { $_.LastWriteTimeUtc.Ticks })
        $r5 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run3' -Credential `$global:Cred -RepairIdpMetadata" -WorkingDirectory $script:Work
        (Flat $r5.Lines) | Should -Not -Match 're-wrapped \('
        @(Get-ChildItem $run3 -Recurse -File -Filter '*-rewrapped.xml' | ForEach-Object { $_.LastWriteTimeUtc.Ticks }) | Should -Be $stamps
    }
    It 'Export on a console asks once and writes the copies on yes; -NoSamlMetadata says no copy can be written; Verify ignores the switch' {
        $out = Join-Path $script:Work 'out-expc'
        $c = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$($script:Work)/exp.csv' -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1 -Only UAG1,UAG6" -Answers @('yes') -WorkingDirectory $script:Work
        $c.ExitCode | Should -Be 0 -Because $c.Output
        $c.Flat | Should -Match 'Re-wrap the IdP signing certificate as CA:FALSE for this run\? \(yes/no\): <<yes>>'
        ([regex]::Matches($c.Flat, 'Re-wrap the IdP signing certificate')).Count | Should -Be 1
        $c.Flat | Should -Match 'ANSWERS-LEFT: 0'
        @(Get-ChildItem (Join-Path $out 'runs') -Recurse -File -Filter '*-rewrapped.xml').Count | Should -Be 2
        $outN = Join-Path $script:Work 'out-expn'
        $n = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$($script:Work)/exp.csv' -OutputRoot '$outN' -Credential `$global:Cred -ThrottleLimit 1 -Only UAG1 -NoSamlMetadata -RepairIdpMetadata" -WorkingDirectory $script:Work
        $n.ExitCode | Should -Be 0 -Because $n.Output
        (Flat $n.Lines) | Should -Match '\[note\] -RepairIdpMetadata with -NoSamlMetadata: no IdP metadata XML is saved in this run, so no re-wrapped copy can be written\.'
        (Flat $n.Lines) | Should -Match '\[note\] no IdP metadata XML was saved for UAG1 \(-NoSamlMetadata\), so no re-wrapped copy is written for the CA:TRUE signing certificate'
        @(Get-ChildItem (Join-Path $outN 'runs') -Recurse -File -Filter '*rewrapped*') | Should -BeNullOrEmpty
        $v = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Verify -Workbook '$($script:Work)/exp.csv' -OutputRoot '$outN' -Credential `$global:Cred -Only NOPE -RepairIdpMetadata" -WorkingDirectory $script:Work
        (Flat $v.Lines) | Should -Match '\[ignored\] -RepairIdpMetadata: an Export, Import, Deploy or Cycle switch\.'
    }
    It 'Deploy dry run: refused with nobody to ask, planned with the switch, nothing written either way' {
        $out = Join-Path $script:Work 'out-dep'
        $args0 = "-Mode Deploy -Workbook '$($script:Work)/dep.csv' $($script:DArgs) -OutputRoot '$out' -VCenterCredential `$vc -Browser chrome"
        $iniHash = Get-FileSha $script:SamlIni; $xmlHash = Get-FileSha $script:CaXml
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments $args0 -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $flat = Flat $r.Lines
        $flat | Should -Match "row 2 \[UAG5\]: \[IDPExternalMetadata1\] metadataXmlFile: the signing certificate of the admin IdP '$([regex]::Escape($script:Entity))' is marked CA:TRUE \(idp\.xml\); UAG 26\.06 to 26\.09\.0 drop it \(UAG-14582; the OVA is release 26\.09\.0\), so the admin SAML login of the new appliance would fail while its INI turns the local admin off\. Give -RepairIdpMetadata"
        $flat | Should -Match '1 validation error\(s\)\. Nothing was done\.'
        Test-Path -LiteralPath $out | Should -BeFalse -Because 'a refused dry run creates nothing under the output folder'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "$args0 -RepairIdpMetadata" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $flat2 = Flat $r2.Lines
        $flat2 | Should -Match ('Prepared INI for UAG5: 1 key set \(saml\.ini is the source; it is not written\) From -RepairIdpMetadata: \[IDPExternalMetadata1\] metadataXmlFile deploy/UAG5/idp-rewrapped\.xml in the run folder \(written at apply; the INI and idp\.xml stay as they are\) \(the INI points at idp\.xml; IdP ''' + [regex]::Escape($script:Entity) + ''': 1 certificate value\(s\) re-wrapped as CA:FALSE over the same public key')
        $flat2 | Should -Match 'Notes: - the re-wrapped copy is an interim measure'
        $flat2 | Should -Match 'DRY RUN: nothing was created'
        Test-Path -LiteralPath $out | Should -BeFalse -Because 'the copy is computed in the dry run and written with -Apply only'
        Get-FileSha $script:SamlIni | Should -Be $iniHash; Get-FileSha $script:CaXml | Should -Be $xmlHash
        @(Get-ChildItem $script:IniDir -File -Filter '*rewrapped*') | Should -BeNullOrEmpty
    }
    It 'Deploy on a console: the one question; a guided dry run answered yes prints the line again with -RepairIdpMetadata' {
        $out = Join-Path $script:Work 'out-depc'
        $c = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments "-Guide -NoAddressProbe -VCenterCredential `$vc -PackageRelease 26.09 -Browser chrome -ThrottleLimit 1" `
                -Answers @('Deploy', "$($script:Work)/dep.csv", $out, "$($script:Pkg)/uagdeploy.ps1", '', $script:IniDir, 'yes', 'no') -WorkingDirectory $script:Work
        $c.ExitCode | Should -Be 0 -Because $c.Output
        $c.Flat | Should -Match 'Re-wrap the IdP signing certificate as CA:FALSE for this run\? \(yes/no\): <<yes>>'
        $c.Flat | Should -Match 'From the re-wrap question of this run \(answered yes\): \[IDPExternalMetadata1\] metadataXmlFile deploy/UAG5/idp-rewrapped\.xml in the run folder .* \(the INI points at idp\.xml; IdP '
        $c.Flat | Should -Match 'With the answers of the dry run \(-RepairIdpMetadata\), the same run without questions:'
        $c.Flat.Substring($c.Flat.IndexOf('With the answers of the dry run')) | Should -Match '-Mode Deploy .*-RepairIdpMetadata'
        $c.Flat | Should -Match 'Ended as a dry run: nothing was created and nothing was changed\.'
        $c.Flat | Should -Match 'ANSWERS-LEFT: 0'
        Test-Path -LiteralPath $out | Should -BeFalse
    }
    It 'Deploy with -Apply writes the copy and the pointer before the child runs; the resume takes the switch back and reuses both' {
        Get-ChildItem -LiteralPath $script:Pkg -Filter 'log-*.txt' -File | Remove-Item -Force
        $null = Write-TestIni -Name 'e2e.ini' -Metadata $script:CaXml -VmName 'UAG5NEW'
        [IO.File]::WriteAllText((Join-Path $script:Work 'depa.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,e2e.ini,Y`n")
        $out = Join-Path $script:Work 'out-depa'
        $iniHash = Get-FileSha (Join-Path $script:IniDir 'e2e.ini'); $xmlHash = Get-FileSha $script:CaXml
        # The browser login of the verification needs a console: the row ends there, after the child, with nothing started.
        $tail = "-VCenterCredential `$vc -Browser '$($script:Work)/no-such-browser' -Apply -Force -RootPassword `$root -AdminPassword `$admin -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Deploy -Workbook '$($script:Work)/depa.csv' $($script:DArgs) -OutputRoot '$out' -RepairIdpMetadata $tail" -WorkingDirectory $script:Work
        $flat = Flat $r.Lines
        $run = (Get-ChildItem (Join-Path $out 'runs'))[0].FullName
        $copy = Join-Path $run 'deploy' 'UAG5' 'idp-rewrapped.xml'
        $prepared = Join-Path $run 'deploy' 'UAG5' 'UAG5NEW.prepared.ini'
        $flat | Should -Match ("re-wrapped: IdP '$([regex]::Escape($script:Entity))', idp\.xml: 1 certificate value\(s\) re-wrapped as CA:FALSE over the same public key .*; the copy: " + [regex]::Escape($copy))
        # The run names its folder once; the prepared INI is then named by its path under it.
        $flat | Should -Match ('Run folder: ' + [regex]::Escape($run))
        $flat | Should -Match ('Prepared INI of UAG5: ' + [regex]::Escape((Join-Path 'deploy' 'UAG5' 'UAG5NEW.prepared.ini')))
        Test-Path -LiteralPath $prepared -PathType Leaf | Should -BeTrue
        $flat | Should -Match 'UAG virtual appliance UAG5NEW deployed successfully' -Because 'the child ran from the prepared INI'
        $flat.IndexOf('re-wrapped: IdP') | Should -BeLessThan $flat.IndexOf('UAG virtual appliance UAG5NEW deployed successfully')
        (Get-MetaFacts ([IO.File]::ReadAllText($copy))).Ca | Should -Be 'CA:FALSE'
        (Get-MetaFacts ([IO.File]::ReadAllText($copy))).Spki | Should -Be (Get-CertFacts $script:RsaCa).Spki
        @(Get-Content $prepared | Where-Object { $_ -like 'metadataXmlFile=*' }) | Should -Be @("metadataXmlFile=$copy")
        Get-FileSha (Join-Path $script:IniDir 'e2e.ini') | Should -Be $iniHash; Get-FileSha $script:CaXml | Should -Be $xmlHash
        $st = Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        @($st.steps.prepare.files) | Should -Be @($prepared, $copy)
        $st.steps.deploy.result | Should -Be 'ok'
        (Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).parameters.RepairIdpMetadata | Should -BeTrue
        $stamp = (Get-Item $copy).LastWriteTimeUtc
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' $tail" -WorkingDirectory $script:Work
        $flat2 = Flat $r2.Lines
        $flat2 | Should -Match '\[resume\] from the run, not given again: .*-RepairIdpMetadata'
        $flat2 | Should -Match ('Prepared INI for UAG5: 1 key set \(e2e\.ini is the source; it is not written; reused from the run folder, nothing asked again\) From -RepairIdpMetadata: \[IDPExternalMetadata1\] metadataXmlFile ' + [regex]::Escape($copy) + ' \(the INI points at idp\.xml; IdP ')
        $flat2 | Should -Not -Match 'Validation failed'
        (Get-Item $copy).LastWriteTimeUtc | Should -Be $stamp -Because 'the resume reuses the copy of the run'
    }
    It 'Cycle: a row whose import would need the switch is refused right after its export, nothing shut down; the resume with -RepairIdpMetadata goes on and the import sends the re-wrapped copy' {
        # The stand-in package marks a VM as deployed by a log file: none is left from another test.
        Get-ChildItem -LiteralPath $script:Pkg -Filter 'log-*.txt' -File | Remove-Item -Force
        [IO.File]::WriteAllText((Join-Path $script:IniDir 'cyc.ini'), $script:IniBase.Replace('%NAME%', 'UAG5NEW'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'cyc.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,VmName`nuag5-adm.example.test,UAG5,Prod,9443,cyc.ini,Y,UAG5`n")
        # The appliance being replaced has admin SAML on, with the CA:TRUE metadata of the fixture.
        $pre = $script:Prelude + "`$global:Store['uag5'] = @'`n$($script:Agg5On)`n'@`n"
        $out = Join-Path $script:Work 'out-cyc'
        $tail = "-VCenterCredential `$vc -Credential `$global:Cred -Browser '$($script:Work)/no-such-browser' -Apply -Force -RootPassword `$root -AdminPassword `$admin -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "-Mode Cycle -Workbook '$($script:Work)/cyc.csv' $($script:DArgs) -OutputRoot '$out' -InPlace -ImportAfterDeploy -AllowAdminSamlChange -SettleTimeoutMinutes 0 $tail; `$global:Power | ConvertTo-Json | Out-File '$($script:Work)/power-cyc.json'; `$global:Calls | Out-File '$($script:Work)/calls-cyc.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $flat = Flat $r.Lines
        $flat | Should -Match '\[note\] -ImportAfterDeploy with -AllowAdminSamlChange and no -RepairIdpMetadata: a row whose export has admin SAML on with an IdP signing certificate marked CA:TRUE, while its INI leaves admin SAML off and the OVA is 26\.06 to 26\.09\.0, is refused right after its export, before any rename or shutdown \(UAG-14582\)\. Nothing is asked in the middle of a cycle; -RepairIdpMetadata is the consent\.'
        $flat | Should -Match "\[FAILED\] UAG5NEW: the export of UAG5 has admin SAML on, its metadata for the admin IdP \S+ carries a signing certificate marked CA:TRUE, and the INI of its replacement 'UAG5NEW' leaves admin SAML off: .* Refused here, before anything is changed: nothing is renamed, shut down or deployed for this row\. Give -RepairIdpMetadata on a -Resume of this run"
        (Get-Content (Join-Path $script:Work 'power-cyc.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'POWERED_ON' -Because 'the old appliance keeps serving'
        (Get-Content (Join-Path $script:Work 'calls-cyc.txt') -Raw) | Should -Not -Match 'guest/power|power\?action=stop|/sdk'
        $run = (Get-ChildItem (Join-Path $out 'runs'))[0].FullName
        $st = Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $st.steps.export.result | Should -Be 'ok'; $st.steps.deploy.result | Should -Be 'failed'
        $st.steps.PSObject.Properties['shutdown'] | Should -BeNullOrEmpty
        Test-Path (Join-Path $run 'deploy' 'UAG5') | Should -BeFalse -Because 'nothing was deployed'
        # The resume with the switch: the row goes on; the import re-wraps the metadata of the body (case a).
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "-Resume '$run' -RepairIdpMetadata $tail; Save-StubStore '$($script:Work)/store-cyc.json'" -WorkingDirectory $script:Work
        $flat2 = Flat $r2.Lines
        $flat2 | Should -Not -Match 'Refused here, before anything is changed'
        $flat2 | Should -Match 'UAG virtual appliance UAG5NEW deployed successfully'
        $flat2 | Should -Match 're-wrapped \(-RepairIdpMetadata\): IdP \S+ 1 certificate value\(s\) re-wrapped as CA:FALSE over the same public key'
        $st2 = Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $st2.steps.import.result | Should -Be 'ok' -Because $st2.steps.import.detail
        $st2.steps.import.detail | Should -Match 'metadata re-wrapped as CA:FALSE over the same public key \(-RepairIdpMetadata; saved as '
        @(Get-ChildItem (Join-Path $run 'import' 'UAG5') -File -Filter '*-SAML-IdP-*-rewrapped.xml').Count | Should -Be 1
        # The new appliance (the stub's uag1 store) holds admin SAML on with the re-wrapped certificate.
        $new = (Get-Content (Join-Path $script:Work 'store-cyc.json') -Raw | ConvertFrom-Json).uag1
        (Get-UagSettingsFlag -Settings ($new | ConvertFrom-Json -Depth 100) -Path 'adminSAMLSettings.enable') | Should -BeTrue
        $facts = Get-MetaFacts (Get-AggregateMetadataXml $new)
        $facts.Ca | Should -Be 'CA:FALSE'; $facts.Spki | Should -Be (Get-MetaFacts (Get-AggregateMetadataXml $script:Agg5On)).Spki
    }
    It 'Import: the dry run names the file''s certificate and, with -TestConnection, the case; the apply re-wraps case (b) and refuses case (a) without the switch' {
        $jf = Join-Path $script:Work 'jf'; $null = New-Item -ItemType Directory -Path $jf -Force
        [IO.File]::WriteAllText((Join-Path $jf 'UAG6.json'), $script:Agg6)
        [IO.File]::WriteAllText((Join-Path $jf 'UAG5.json'), $script:Agg5On)
        [IO.File]::WriteAllText((Join-Path $script:Work 'imp.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,Order`nuag6-adm.example.test,UAG6,Prod,9443,,Y,1`nuag5-adm.example.test,UAG5,Prod,9443,,Y,2`n")
        $out = Join-Path $script:Work 'out-imp'
        $base = "-Mode Import -Workbook '$($script:Work)/imp.csv' -JsonFolder '$jf' -OutputRoot '$out' -Credential `$global:Cred -SettleTimeoutMinutes 0 -NoSideObjects"
        $d = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "$base -TestConnection -AllowAdminSamlChange" -WorkingDirectory $script:Work
        $d.ExitCode | Should -Be 0 -Because $d.Output
        $flat = Flat $d.Lines
        # Both files carry the certificate: the warning is said once, under the heading naming both rows.
        $flat | Should -Match 'All 2 rows \(UAG6, UAG5\) \[warn\] '
        ([regex]::Matches($flat, '\[warn\] the file turns admin SAML on and its metadata for the admin IdP \S+ carries a signing certificate marked CA:TRUE; UAG 26\.06 to 26\.09\.0 drop it \(UAG-14582\)')).Count | Should -Be 1 -Because 'a warning both rows hold is printed once'
        $flat | Should -Match 'IdP metadata repair \(UAG-14582\): the file''s metadata for the admin IdP \S+ carries a signing certificate marked CA:TRUE, and this appliance reports release 26\.09\.0\. Case \(b\), the appliance holds the same certificate: without -RepairIdpMetadata the import goes on unchanged with a warning'
        $flat | Should -Match 'Case \(a\), the import changes the admin SAML login: refused without -RepairIdpMetadata \(on a console the apply asks once\)'
        $flat | Should -Match 'DRY RUN: nothing was sent to any appliance'
        # The apply without the switch: UAG6 (case b) goes on with a warning, UAG5 (case a) is refused and stops the run.
        $a1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "$base -AllowAdminSamlChange -Apply -Force; Save-StubStore '$($script:Work)/store-a1.json'" -WorkingDirectory $script:Work
        $a1.ExitCode | Should -Be 1
        $f1 = Flat $a1.Lines
        $f1 | Should -Match '\[warn\] UAG6: the admin IdP \S+ keeps a signing certificate marked CA:TRUE\. The appliance holds the same one, so this import makes nothing worse'
        $f1 | Should -Match "\[FAILED\] UAG5 at step 'admin-saml': admin SAML change: the metadata of the admin IdP \S+ in the file carries a signing certificate marked CA:TRUE, which UAG 26\.06 to 26\.09\.0 drop .* Pass -RepairIdpMetadata"
        $s1 = Get-Content (Join-Path $script:Work 'store-a1.json') -Raw | ConvertFrom-Json
        (Get-UagSettingsFlag -Settings ($s1.uag5 | ConvertFrom-Json -Depth 100) -Path 'adminSAMLSettings.enable') | Should -BeFalse -Because 'the refused appliance is unchanged'
        (Get-MetaFacts (Get-AggregateMetadataXml $s1.uag6)).Ca | Should -Be 'CA:TRUE'
        # The apply with the switch: both bodies carry the re-wrapped copy, each saved in its import folder.
        $out2 = Join-Path $script:Work 'out-imp2'
        $a2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "$($base.Replace($out, $out2)) -AllowAdminSamlChange -RepairIdpMetadata -Apply -Force; Save-StubStore '$($script:Work)/store-a2.json'" -WorkingDirectory $script:Work
        $a2.ExitCode | Should -Be 0 -Because $a2.Output
        $f2 = Flat $a2.Lines
        ([regex]::Matches($f2, 're-wrapped \(-RepairIdpMetadata\): IdP ')).Count | Should -Be 2
        ([regex]::Matches($f2, 'interim measure')).Count | Should -Be 1
        $f2 | Should -Match 'read-back equals the file'
        $s2 = Get-Content (Join-Path $script:Work 'store-a2.json') -Raw | ConvertFrom-Json
        foreach ($k in 'uag5', 'uag6') {
            $facts = Get-MetaFacts (Get-AggregateMetadataXml $s2.$k)
            $facts.Ca | Should -Be 'CA:FALSE' -Because "the appliance $k holds the re-wrapped copy"
            $facts.Spki | Should -Be (Get-MetaFacts (Get-AggregateMetadataXml $script:Agg6)).Spki
        }
        (Get-UagSettingsFlag -Settings ($s2.uag5 | ConvertFrom-Json -Depth 100) -Path 'adminSAMLSettings.enable') | Should -BeTrue
        $run2 = (Get-ChildItem (Join-Path $out2 'runs'))[0].FullName
        foreach ($n in 'UAG5', 'UAG6') { @(Get-ChildItem (Join-Path $run2 'import' $n) -File -Filter '*-SAML-IdP-*-rewrapped.xml').Count | Should -Be 1 }
        (Get-Content (Join-Path $jf 'UAG6.json') -Raw) | Should -BeExactly $script:Agg6 -Because 'the file being imported is never written'
        # On a console without the switch: one question for the two appliances of the run.
        $out3 = Join-Path $script:Work 'out-imp3'
        $c = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments "$($base.Replace($out, $out3)) -AllowAdminSamlChange -Apply -Force" -Answers @('yes') -WorkingDirectory $script:Work
        $c.ExitCode | Should -Be 0 -Because $c.Output
        ([regex]::Matches($c.Flat, 'Re-wrap the IdP signing certificate as CA:FALSE for this run\? \(yes/no\): <<yes>>')).Count | Should -Be 1
        ([regex]::Matches($c.Flat, 're-wrapped \(yes at the re-wrap question of this run\): IdP ')).Count | Should -Be 2
        $c.Flat | Should -Match 'ANSWERS-LEFT: 0'
    }
}
