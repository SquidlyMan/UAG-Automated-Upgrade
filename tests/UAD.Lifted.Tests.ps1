# UAG-Automated-Deploy.ps1: the lifted Certificate Manager blocks
# (sections E and J of the script). Drift against the reference copy, the INI
# builder against the golden baselines, the certificate inventory and its
# backup (private keys never written), the SAML metadata backup, the export
# orchestrator with the readers shadowed. The drift check needs the tools and
# the reference copy of the development tree: it skips in the customer
# package. Nothing reaches a network.
BeforeDiscovery {
    # One test per Admin UI baseline pair in a folder of tests/fixtures (none in a customer package):
    # <name>-<YYMM>.json (the aggregate), <name>-<YYMM>.adminui.ini (the
    # appliance's own export) and, optionally, <name>-<YYMM>.system.json
    # (GET /rest/v1/config/system, for the ssh keys the aggregate omits).
    $pairs = @()
    foreach ($dir in @(Get-ChildItem (Join-Path $PSScriptRoot 'fixtures') -Directory | Where-Object { Test-Path (Join-Path $_.FullName '*.adminui.ini') } | ForEach-Object FullName)) {
        foreach ($j in (Get-ChildItem $dir -Filter '*.json' | Where-Object { $_.Name -notlike '*.system.json' } | Sort-Object Name)) {
            $ini = Join-Path $dir ($j.BaseName + '.adminui.ini')
            if (-not (Test-Path $ini)) { continue }
            $sys = Join-Path $dir ($j.BaseName + '.system.json')
            $known = Join-Path $dir ($j.BaseName + '.expected-diff.txt')
            $pairs += @{ Name = $j.BaseName; Json = $j.FullName; Ini = $ini; System = $(if (Test-Path $sys) { $sys } else { $null })
                         Known = $(if (Test-Path $known) { $known } else { $null })
                         Release = $(if ($j.BaseName -match '-(\d{4})$') { [int]$Matches[1] } else { 2609 }) }
        }
    }
    if ($pairs.Count -eq 0) { $pairs = @(@{ Name = 'none'; Json = $null; Ini = $null; System = $null; Known = $null; Release = 0 }) }
    $script:BaselinePairs = $pairs
}
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-lifted-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Settings = Get-Content (Get-FixturePath 'json/settings-uag3-full.json') -Raw | ConvertFrom-Json -Depth 100
    $script:CaPem = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-ca.pem'))
    $script:_runStamp = '20261101-120000'
    $script:UagLiftedLog = [System.Collections.Generic.List[string]]::new()
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Lifted blocks against the reference copy' -Skip:(-not (Test-Path (Join-Path $PSScriptRoot '..' 'tools' 'Compare-LiftedBlocks.ps1'))) {
    It 'carries every lifted function byte for byte, every adapter with the reference parameters, every citation current' {
        $rows = @(& (Join-Path $script:RepoRoot 'tools' 'Compare-LiftedBlocks.ps1') -PassThru -Quiet)
        $rows.Count | Should -BeGreaterThan 35
        @($rows | Where-Object { $_.Result -notin @('same', 'adapted, parameters equal') }) | Should -BeNullOrEmpty
        @($rows | Where-Object Mode -eq 'verbatim').Count | Should -BeGreaterThan 25
    }
}

Describe 'ConvertTo-IniText (lifted INI builder)' {
    It 'renders the deployable INI of the fixture as the golden baseline, with the side files' {
        $side = @{}
        $lines = @(ConvertTo-IniText -Settings $script:Settings -Release 2609 -SideFiles $side -SideFilePath 'STEM')
        (($lines -join "`r`n") + "`r`n") | Should -Be ([IO.File]::ReadAllText((Get-FixturePath 'ini-golden/uag3-full.deploy.ini')))
        @($side.Keys | Sort-Object) | Should -Be @('STEM-General-sshPublicKey1.pub', 'STEM-Horizon-proxyBlastPemCert.pem', 'STEM-Horizon-trustedCert1.pem', 'STEM-IDPExternalMetadata1-metadataXmlFile.xml')
        $side['STEM-IDPExternalMetadata1-metadataXmlFile.xml'] | Should -BeOfType [byte]
        [Text.Encoding]::UTF8.GetString($side['STEM-IDPExternalMetadata1-metadataXmlFile.xml']) | Should -Match '^<\?xml.*urn:oasis:names:tc:SAML:2\.0:metadata'
        $side['STEM-Horizon-trustedCert1.pem'] | Should -Match '-----BEGIN CERTIFICATE-----'
        $lines | Should -Contain 'ipMode0=STATICV4'
        $lines | Should -Contain 'tunnelGatewayEnabled=true'
        $lines | Should -Contain '[AirwatchSecureEmailGateway]'
        $lines | Should -Contain 'metadataXmlFile=STEM-IDPExternalMetadata1-metadataXmlFile.xml'
        $lines | Should -Not -Contain '[SAMLServiceProviderMetadata]'
        ($lines -join "`n") | Should -Not -Match 'PRIVATE KEY'
    }
    It 'renders the byte-exact Admin UI form (2609): quoting, empty pointers, UI order' {
        $side = @{}
        $lines = @(ConvertTo-IniText -Settings $script:Settings -AdminUI -Release 2609 -SideFiles $side -SideFilePath 'STEM')
        (($lines -join "`r`n") + "`r`n") | Should -Be ([IO.File]::ReadAllText((Get-FixturePath 'ini-golden/uag3-full.adminui-2609.ini')))
        $lines | Should -Contain 'landingPagePath="/portal/#/launchitems"'
        $lines | Should -Contain 'metadataXmlFile='
        $lines | Should -Contain 'proxyBlastPemCert='
        $lines | Should -Not -Contain 'identifier=VIEW'
    }
    It 'writes the uploaded SP metadata section when the list carries items' {
        $copy = $script:Settings | ConvertTo-Json -Depth 100 | ConvertFrom-Json -Depth 100
        $copy.serviceProviderMetadataList = [pscustomobject]@{ items = @([pscustomobject]@{ spName = 'vidm'; metadataXml = '<md:EntityDescriptor xmlns:md="urn:oasis:names:tc:SAML:2.0:metadata" entityID="x"/>'; encryptAssertion = $true }) }
        $side = @{}
        $lines = @(ConvertTo-IniText -Settings $copy -Release 2609 -SideFiles $side -SideFilePath 'STEM')
        $lines | Should -Contain '[SAMLServiceProviderMetadata]'
        $lines | Should -Contain 'spName1=vidm'
        $lines | Should -Contain 'metadataXml1=STEM-SAMLServiceProviderMetadata-metadataXml1.xml'
        $lines | Should -Contain 'encryptAssertion1=true'
        $side.Keys | Should -Contain 'STEM-SAMLServiceProviderMetadata-metadataXml1.xml'
    }
    It 'matches the Admin UI export of <Name> byte for byte (release <Release>), or exactly the documented differences' -ForEach $script:BaselinePairs {
        if (-not $Json) { Set-ItResult -Skipped -Because 'no captures yet (the Admin UI baselines)'; return }
        $s = Get-Content $Json -Raw | ConvertFrom-Json -Depth 100
        $merged = @()
        if ($System) {
            # The ssh* keys the aggregate omits, merged as Export-UagSettings does
            # from GET /rest/v1/config/system.
            $sys = Get-Content $System -Raw | ConvertFrom-Json -Depth 100
            foreach ($sp in $sys.PSObject.Properties) {
                if ($sp.Name -like 'ssh*' -and -not $s.systemSettings.PSObject.Properties[$sp.Name]) { $s.systemSettings | Add-Member -NotePropertyName $sp.Name -NotePropertyValue $sp.Value; $merged += $sp.Name }
            }
        }
        # A JSON written by -Mode Export already carries the five ssh* keys
        # (Export-UagSettings merges them), so such a pair proves them without
        # a .system.json next to it.
        $sshKeys = @('sshEnabled', 'sshInterface', 'sshKeyAccessEnabled', 'sshPasswordAccessEnabled', 'sshPort')
        $sshProven = [bool]$System -or (@($sshKeys | Where-Object { $s.systemSettings.PSObject.Properties[$_] }).Count -eq $sshKeys.Count)
        $lines = @(ConvertTo-IniText -Settings $s -AdminUI -Release $Release -SideFiles @{} -SideFilePath '')
        $built = ($lines -join "`r`n") + "`r`n"
        $ui = [IO.File]::ReadAllText($Ini).TrimStart([char]0xFEFF)
        if ($ui -notmatch "`r`n") { $ui = $ui -replace "`n", "`r`n" }
        # The export ends with CRLF after its last (empty) line, as the builder's line list does.
        $uiBody = if ($ui.EndsWith("`r`n")) { $ui.Substring(0, $ui.Length - 2) } else { $ui }
        $uiLines = @($uiBody -split "`r`n")
        $sshRx = '^ssh(Enabled|Interface|KeyAccessEnabled|PasswordAccessEnabled|Port)='
        $want = if ($sshProven) { $uiLines } else { @($uiLines | Where-Object { $_ -notmatch $sshRx }) }
        $diff = @(Compare-Object -ReferenceObject $want -DifferenceObject $lines -SyncWindow 500 | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" })
        if ($Known) {
            # A documented defect of the lifted builder (the file says which):
            # the differences must be exactly the known ones, nothing else.
            $expected = @(Get-Content $Known | Where-Object { $_ -notmatch '^#' })
            (($diff | Sort-Object) -join "`n") | Should -Be (($expected | Sort-Object) -join "`n") -Because "only the differences listed in $(Split-Path -Leaf $Known) are known"
        } else {
            ($diff -join "`n") | Should -BeNullOrEmpty -Because "every line of the Admin UI export should be rebuilt ('<=' only in the export, '=>' only in the rebuild)"
            $built | Should -Be (($want -join "`r`n") + "`r`n") -Because 'the order and the bytes should match'
        }
        if (-not $sshProven) {
            Set-ItResult -Skipped -Because "$($lines.Count) lines match byte for byte; the five ssh keys the aggregate omits are unproven until $(Split-Path -Leaf ($Json -replace '\.json$', '.system.json')) (GET /rest/v1/config/system) sits next to the pair, or the pair's JSON comes from a -Mode Export run"
        }
    }
}

Describe 'Certificate inventory and backup (lifted)' {
    It 'finds every certificate location of the fixture and parses the public certificates' {
        $recs = @(Get-UagCertInventory -Settings $script:Settings -AuthMethods $null -SystemSettings $null -ServerCerts @())
        $recs.Count | Should -BeGreaterOrEqual 4
        $trusted = $recs | Where-Object { $_.Location -eq 'Horizon' -and $_.Kind -eq 'Trusted' }
        $trusted.Parsed | Should -BeTrue; $trusted.IsCA | Should -BeTrue; $trusted.Subject | Should -Match 'UAG Test Root CA'; $trusted.Name | Should -Be 'corp-root'
        $proxy = $recs | Where-Object { $_.Location -eq 'ProxyCert:Blast' }
        $proxy.Parsed | Should -BeTrue; $proxy.Subject | Should -Match 'CN=uag1\.example\.test'
        $seg = $recs | Where-Object { $_.Location -eq 'SEG:SSL' }
        $seg.Parsed | Should -BeFalse; $seg.Sha1 | Should -Be 'AABBCCDDEEFF00112233445566778899AABBCCDD'
        $idp = $recs | Where-Object { $_.Location -like 'IdP:https://idp.example.test*' }
        $idp.Kind | Should -Be 'Signing'; $idp.Parsed | Should -BeTrue; $idp.Subject | Should -Match 'CN=idp\.example\.test'
        @($recs | Where-Object Kind -eq 'PrivateKeyPresent') | Should -BeNullOrEmpty
    }
    It 'writes one PEM per public certificate in the Certificate Manager naming and never a private key' {
        $dir = Join-Path $script:Work 'inv'
        $recs = @(Get-UagCertInventory -Settings $script:Settings -AuthMethods $null -SystemSettings $null -ServerCerts @())
        $recs += New-UagCertRecord -Location 'JwtIssuer:x' -Kind 'PrivateKeyPresent' -Name 'key' -Source 's' -RawLength 10
        $bad = New-UagCertRecord -Location 'Weird' -Kind 'Trusted' -Name 'leak' -Source 's'
        $bad.Pem = "-----BEGIN CERTIFICATE-----`nAAAA`n-----END CERTIFICATE-----`n-----BEGIN RSA PRIVATE KEY-----`nBBBB`n-----END RSA PRIVATE KEY-----`n"
        $recs += $bad
        $res = Save-UagCertInventory -Records $recs -Dir $dir -Hostname 'uag3-adm.example.test' 6>$null
        @($res.Saved).Count | Should -Be 3
        @($res.Saved | ForEach-Object { Split-Path -Leaf $_ } | Sort-Object) | Should -Be @(
            'uag3-adm.example.test-Horizon-corp-root-20261101-120000.pem',
            'uag3-adm.example.test-IdP-https-idp.example.test-SAAS-API-1.0-GET-metadata-idp.xml-signing-20261101-120000.pem',
            'uag3-adm.example.test-ProxyCert-Blast-Proxy-20261101-120000.pem')
        @($res.Skipped).Count | Should -Be 2
        ($res.Skipped -join ';') | Should -Match 'never written'
        @($res.ThumbprintOnly) | Should -Contain 'SEG:SSL / seg'
        Get-ChildItem $dir -File | ForEach-Object { Select-String -Path $_.FullName -Pattern 'PRIVATE KEY' -SimpleMatch -Quiet | Should -BeFalse }
    }
    It 'saves the two interface chains without a key, and refuses a chain carrying one' {
        $dir = Join-Path $script:Work 'chains'
        $chain = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem'))
        Save-RawChain -Raw $chain -TargetEntity 'end_user' -DisplayName 'Internet Interface' -Dir $dir -Hostname 'h1' 6>$null
        Test-Path (Join-Path $dir 'h1-Internet_Interface-20261101-120000.pem') | Should -BeTrue
        $withKey = $chain + "-----BEGIN PRIVATE KEY-----`nZZZZ`n-----END PRIVATE KEY-----`n"
        Save-RawChain -Raw $withKey -TargetEntity 'admin' -DisplayName 'Admin Interface' -Dir $dir -Hostname 'h1' 6>$null 3>$null
        $saved = [IO.File]::ReadAllText((Join-Path $dir 'h1-Admin_Interface-20261101-120000.pem'))
        $saved | Should -Not -Match 'PRIVATE KEY'
        $saved | Should -Match 'BEGIN CERTIFICATE'
        $rec = ConvertTo-UagServerCertRecord -Details $null -Raw $chain -Entity 'end_user' -DisplayName 'Internet Interface'
        $rec.Location | Should -Be 'Server:Internet'; $rec.Parsed | Should -BeTrue; $rec.Subject | Should -Match 'uag1\.example\.test'
    }
}

Describe 'SAML metadata set and backup (lifted, v1.07)' {
    It 'collects the IdP metadata from the aggregate (exact bytes) and the SP uploads from /v1/config/sp-metadata when the aggregate list is empty' {
        function Invoke-UagJsonGet { param([string]$Token, [string]$Path)
            if ($Path -eq 'v1/config/sp-metadata') { return (Get-Content (Get-FixturePath 'xml/sp-metadata-list.json') -Raw | ConvertFrom-Json -Depth 20) }
            return $null }
        $set = @(Get-UagSamlMetadataSet -Token '' -Settings $script:Settings)
        @($set | ForEach-Object Kind) | Should -Be @('IdP', 'SP')
        $set[0].Bytes | Should -Not -BeNullOrEmpty
        [Convert]::ToBase64String($set[0].Bytes) | Should -Be $script:Settings.idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[0].metadata
        $set[1].Name | Should -Be 'vidm'; $set[1].Source | Should -Match 'sp-metadata'
        $dir = Join-Path $script:Work 'saml'
        $res = Save-UagSamlMetadata -Records $set -Dir $dir -Hostname 'h1' 6>$null
        @($res.Saved | ForEach-Object { Split-Path -Leaf $_ }) | Should -Be @(
            'h1-SAML-IdP-https-idp.example.test-SAAS-API-1.0-GET-metadata-idp.xml-20261101-120000.xml', 'h1-SAML-SP-vidm-20261101-120000.xml')
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($res.Saved[0])) | Should -Be $script:Settings.idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[0].metadata
    }
}

Describe 'Export-UagSettings (lifted orchestrator) with the readers shadowed' {
    It 'writes the JSON with the ssh keys merged and the SP metadata merged, the INI with BOM and CRLF, the side files next to it' {
        function Get-UagAllSettings { param([string]$Token) return (Get-Content (Get-FixturePath 'json/settings-uag3-full.json') -Raw | ConvertFrom-Json -Depth 100) }
        function Get-UagSystemSettings { param([string]$Token) return (Get-Content (Get-FixturePath 'xml/system-uag3.json') -Raw | ConvertFrom-Json -Depth 20) }
        function Invoke-UagJsonGet { param([string]$Token, [string]$Path) if ($Path -eq 'v1/config/sp-metadata') { return (Get-Content (Get-FixturePath 'xml/sp-metadata-list.json') -Raw | ConvertFrom-Json -Depth 20) }; return $null }
        function Get-UagStats { param([string]$Token) return ([xml](Get-FixtureText 'xml/stats-running.xml')).accessPointStatusAndStats }
        $dir = Join-Path $script:Work 'export'
        Export-UagSettings -Token '' -Dir $dir -Format 'Both' -Hostname 'uag3-adm.example.test' 6>$null
        $json = Join-Path $dir 'uag3-adm.example.test-settings-20261101-120000.json'
        $ini = Join-Path $dir 'uag3-adm.example.test-settings-20261101-120000.ini'
        Test-Path $json | Should -BeTrue; Test-Path $ini | Should -BeTrue
        $obj = Get-Content $json -Raw | ConvertFrom-Json -Depth 100
        $obj.systemSettings.sshInterface | Should -Be 'eth1'
        $obj.serviceProviderMetadataList.items[0].spName | Should -Be 'vidm'
        $bytes = [IO.File]::ReadAllBytes($ini)
        $bytes[0] | Should -Be 0xEF; $bytes[1] | Should -Be 0xBB; $bytes[2] | Should -Be 0xBF
        $text = [IO.File]::ReadAllText($ini)
        $text | Should -Match "\r\n"
        $text | Should -Match '(?m)^spName1=vidm\r?$'
        $text | Should -Match '(?m)^sshInterface=eth1\r?$'
        $text | Should -Match '(?m)^metadataXmlFile=(.+)-IDPExternalMetadata1-metadataXmlFile\.xml\r?$'
        $pointer = ($text -split "`r`n" | Where-Object { $_ -like 'metadataXmlFile=*' }).Substring('metadataXmlFile='.Length)
        [IO.Path]::IsPathRooted($pointer) | Should -BeTrue
        Test-Path $pointer | Should -BeTrue
        Test-Path (Join-Path $dir 'uag3-adm.example.test-settings-20261101-120000-SAMLServiceProviderMetadata-metadataXml1.xml') | Should -BeTrue
        Test-Path (Join-Path $dir 'uag3-adm.example.test-settings-20261101-120000-General-sshPublicKey1.pub') | Should -BeTrue
        $text | Should -Not -Match 'PRIVATE KEY'
    }
}

Describe 'Version and service status readers (lifted)' {
    It 'normalizes uagVersion to a YYMM release' {
        (Get-UagVersion -Stats '26.09.0').Release | Should -Be 2609
        (Get-UagVersion -Stats '25.12.1').Patch | Should -Be 1
        (Get-UagVersion -Stats '26.09').Release | Should -Be 2609
        Get-UagVersion -Stats 'junk' | Should -BeNullOrEmpty
        Get-UagVersion -Stats $null | Should -BeNullOrEmpty
    }
    It 'reads the status child of edgeServiceStatus, never the siblings' {
        $root = ([xml](Get-FixtureText 'xml/stats-partial.xml')).accessPointStatusAndStats
        Get-UagEdgeServiceStatus -Stats $root -Nodes @('viewEdgeServiceStats') | Should -Be 'RUNNING'
        Get-UagEdgeServiceStatus -Stats $root -Nodes @('tunnelGatewayEdgeServiceStats') | Should -Be 'NOT_RUNNING'
        Get-UagEdgeServiceStatus -Stats $root -Nodes @('viewEdgeServiceStats') -Detail | Should -Be 'RUNNING (reachability: Reachable)'
        Get-UagEdgeServiceStatus -Stats $root -Nodes @('segEdgeServiceStats') | Should -BeNullOrEmpty
    }
}

Describe 'Wait-UagQuiesceSettle (lifted from v1.08, adapted)' {
    BeforeAll {
        $script:Polls = [System.Collections.Generic.List[string]]::new()
        $script:Flag = $true; $script:Status = 'QUIESCE'; $script:Tick = 0; $script:Freeze = $false
        function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) $script:Tick++ }
        function Get-UagQuiesceMode { param([string]$Token) $script:Polls.Add("flag=$($script:Flag)"); return $script:Flag }
        function Get-UagStats {
            param([string]$Token)
            # The flag flips at once; the status word follows two polls later (2609).
            if (-not $script:Freeze -and $script:Tick -ge 3) { $script:Status = 'RUNNING' }
            return ([xml]"<accessPointStatusAndStats><overAllStatus><status>$($script:Status)</status></overAllStatus><uagVersion>26.09.0</uagVersion></accessPointStatusAndStats>").accessPointStatusAndStats
        }
        function Write-Log { param([string]$Level, [string]$Message) }
    }
    It 'settles only when the flag and the overall status agree, and returns the stats' {
        $script:Flag = $false; $script:Status = 'QUIESCE'; $script:Tick = 0; $script:Polls.Clear()
        $stats = . { Wait-UagQuiesceSettle -Token '' -Enable $false -TimeoutSeconds 300 -PollSeconds 1 } 6>&1 | Where-Object { $_ -isnot [string] -and $_ -isnot [System.Management.Automation.InformationRecord] }
        $script:Polls.Count | Should -Be 3 -Because 'the status word read QUIESCE on the first two polls'
        (Get-UagProp (Get-UagProp $stats 'overAllStatus') 'status') | Should -Be 'RUNNING'
        Get-UagSettleLine -Stats $stats -Want 'RUNNING' | Should -Be 'overall status RUNNING'
    }
    It 'gives up at the deadline and reports the status as advisory' {
        $script:Flag = $true; $script:Status = 'QUIESCE'; $script:Tick = 0; $script:Freeze = $true; $script:Polls.Clear()
        $stats = . { Wait-UagQuiesceSettle -Token '' -Enable $false -TimeoutSeconds 1 -PollSeconds 0 } 6>&1 | Where-Object { $_ -isnot [string] -and $_ -isnot [System.Management.Automation.InformationRecord] }
        $script:Polls.Count | Should -BeGreaterThan 0
        Get-UagSettleLine -Stats $stats -Want 'RUNNING' | Should -Match 'overall status still QUIESCE at the end of the window \(advisory'
        Get-UagSettleLine -Stats $null -Want 'RUNNING' | Should -Match 'not read from the stats'
    }
}
