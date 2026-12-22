# UAG-Automated-Deploy.ps1 0.11.15: the dry run warns when a Blast or Tunnel URL key of [Horizon]
# carries a path, a query or a fragment after its host and port (/?UDPPort=1443, a trailing /):
# uagdeploy.psm1 26.09 checks these keys in ValidateWebURIOrHostPortAndPromptForCorrection, reads
# everything after the colon as the port and asks for a corrected value. Nothing here reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    . $script:OfflineDefault
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix01115-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:GoodText = [IO.File]::ReadAllText((Get-FixturePath 'ini/good-twonic.ini'))
    function New-HorizonIni([string[]]$HorizonLines) {
        $p = Join-Path $script:Work ('horizon-' + [guid]::NewGuid().ToString('n') + '.ini')
        $text = $script:GoodText.TrimEnd() + "`n" + ($HorizonLines -join "`n") + "`n"
        [IO.File]::WriteAllText($p, $text, [Text.UTF8Encoding]::new($false))
        return $p
    }
    function Get-UrlWarn([string[]]$HorizonLines) {
        return (Get-UagHorizonUrlPathWarning -Ini (ConvertFrom-UagIniLines -Lines (@('[General]', 'name=x', '[Horizon]', 'proxyDestinationUrl=https://cs.example.test') + $HorizonLines)))
    }
}
AfterAll { if ($script:Work -and (Test-Path -LiteralPath $script:Work)) { Remove-Item -LiteralPath $script:Work -Recurse -Force } }

Describe 'Get-UagHorizonUrlPathWarning (0.11.15)' {
    It 'warns for a query after the host and port, naming the key and never the value' {
        $w = Get-UrlWarn @('blastExternalUrl=https://blast.example.test:443/?UDPPort=1443')
        $w | Should -Match '^\[Horizon\] blastExternalUrl has a path or a query'
        $w | Should -Match 'ValidateWebURIOrHostPortAndPromptForCorrection'
        $w | Should -Not -Match 'blast\.example\.test'
    }
    It 'warns for a query with no port, and for a lone trailing slash' {
        Get-UrlWarn @('blastExternalUrl=https://blast.example.test/?UDPPort=1443') | Should -Match 'blastExternalUrl has'
        Get-UrlWarn @('blastExternalUrl=https://blast.example.test:443/') | Should -Match 'blastExternalUrl has'
    }
    It 'is silent for a host and port alone, with or without the scheme' {
        Get-UrlWarn @('blastExternalUrl=https://blast.example.test:443') | Should -BeNullOrEmpty
        Get-UrlWarn @('blastExternalUrl=blast.example.test:443', 'tunnelExternalUrl=https://tunnel.example.test:443') | Should -BeNullOrEmpty
    }
    It 'names every key which carries a path, in the order the module checks them' {
        Get-UrlWarn @('tunnelExternalUrl=https://tunnel.example.test:443/', 'blastInternalUrl=https://203.0.113.23:8443/?UDPPort=1443') |
            Should -Match '^\[Horizon\] blastInternalUrl, tunnelExternalUrl have a path'
    }
    It 'reads each entry of blastUrls, and additionalBlastExternalUrls only without blastUrls, as the module does' {
        Get-UrlWarn @('blastExternalUrl=https://blast.example.test:443', 'blastUrls=https://b2.example.test:443, https://b3.example.test:443/?UDPPort=1443') | Should -Match '\] blastUrls has'
        Get-UrlWarn @('blastExternalUrl=https://blast.example.test:443', 'blastUrls=https://b2.example.test:443', 'additionalBlastExternalUrls=https://b3.example.test:443/?UDPPort=1443') | Should -BeNullOrEmpty
        Get-UrlWarn @('blastExternalUrl=https://blast.example.test:443', 'additionalBlastExternalUrls=https://b3.example.test:443/?UDPPort=1443') | Should -Match '\] additionalBlastExternalUrls has'
    }
    It 'reads tunnelUrls, and additionalTunnelExternalUrls only without tunnelUrls' {
        Get-UrlWarn @('tunnelExternalUrl=https://tunnel.example.test:443', 'tunnelUrls=https://t2.example.test:443/x') | Should -Match '\] tunnelUrls has'
        Get-UrlWarn @('tunnelExternalUrl=https://tunnel.example.test:443', 'tunnelUrls=https://t2.example.test:443', 'additionalTunnelExternalUrls=https://t3.example.test:443/x') | Should -BeNullOrEmpty
    }
    It 'leaves a value with another scheme to the scheme check of the module' {
        Get-UrlWarn @('blastExternalUrl=http://blast.example.test:443/?UDPPort=1443') | Should -BeNullOrEmpty
    }
    It 'is silent with no [Horizon] section and with no INI' {
        Get-UagHorizonUrlPathWarning -Ini (ConvertFrom-UagIniLines -Lines @('[General]', 'name=x')) | Should -BeNullOrEmpty
        Get-UagHorizonUrlPathWarning -Ini $null | Should -BeNullOrEmpty
    }
}

Describe 'The dry-run plan carries the warning (0.11.15)' {
    BeforeAll {
        function New-Row {
            return [pscustomobject]@{ Line = 2; Fqdn = 'uag1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'x.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = '' }
        }
    }
    It 'lists the warning, and no error, for a blastExternalUrl with a UDP port query' {
        $plan = Get-UagDeployPlan -Row (New-Row) -IniPath (New-HorizonIni @('blastExternalUrl=https://blast.example.test:443/?UDPPort=1443')) -DeployDir $script:Pkg -PackageRelease '26.09'
        @($plan.AllWarnings | Where-Object { $_ -match 'blastExternalUrl has a path or a query' }).Count | Should -Be 1
        @($plan.AllErrors | Where-Object { $_ -match 'blastExternalUrl' }).Count | Should -Be 0
    }
    It 'lists no such warning for a blastExternalUrl of a host and port' {
        $plan = Get-UagDeployPlan -Row (New-Row) -IniPath (New-HorizonIni @('blastExternalUrl=https://blast.example.test:443')) -DeployDir $script:Pkg -PackageRelease '26.09'
        @($plan.AllWarnings | Where-Object { $_ -match 'a path or a query' }).Count | Should -Be 0
    }
}

Describe 'No obsolete parameter warns on PowerShell 7.7 (0.11.15)' {
    It 'passes -NoTypeInformation nowhere in the part files' {
        $parts = Join-Path $script:RepoRoot 'src' 'parts'
        if (-not (Test-Path -LiteralPath $parts)) { Set-ItResult -Skipped -Because 'the part files are not shipped in the package'; return }
        $hits = foreach ($f in Get-ChildItem -LiteralPath $parts -Filter '*.ps1') {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$null)
            $ast.FindAll({ param($a) $a -is [System.Management.Automation.Language.CommandParameterAst] -and $a.ParameterName -ieq 'NoTypeInformation' }, $true) |
                ForEach-Object { '{0}:{1}' -f $f.Name, $_.Extent.StartLineNumber }
        }
        @($hits) | Should -BeNullOrEmpty -Because 'PowerShell 7.7 prints an obsolete-parameter warning for it on every run'
    }
    It 'ConvertTo-Csv writes no type line without the parameter (the reader of results.csv)' {
        ([pscustomobject]@{ A = 1 } | ConvertTo-Csv)[0] | Should -Not -Match '^#TYPE'
    }
}
