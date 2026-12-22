# UAG-Automated-Deploy.ps1 0.11.14: the dry run warns when an INI turns admin SAML on and
# leaves signAuthNRequestWithAdminCert missing (or empty) or neither true nor false: the module
# (uagdeploy.psm1 26.09, 6101-6118) then writes false and the appliance signs its admin SAML
# AuthN requests with the Internet interface certificate. Nothing here reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    . $script:OfflineDefault
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix01114-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:GoodText = [IO.File]::ReadAllText((Get-FixturePath 'ini/good-twonic.ini'))
    function New-SamlIni([string[]]$SamlLines) {
        $p = Join-Path $script:Work ('saml-' + [guid]::NewGuid().ToString('n') + '.ini')
        $text = $script:GoodText.TrimEnd() + "`n`n[adminSAMLSettings]`n" + ($SamlLines -join "`n") + "`n"
        [IO.File]::WriteAllText($p, $text, [Text.UTF8Encoding]::new($false))
        return $p
    }
    function Get-SignWarn([string[]]$SamlLines) {
        return (Get-UagAdminSamlSignWarning -Ini (ConvertFrom-UagIniLines -Lines (@('[General]', 'name=x', '[adminSAMLSettings]') + $SamlLines)))
    }
}
AfterAll { if ($script:Work -and (Test-Path -LiteralPath $script:Work)) { Remove-Item -LiteralPath $script:Work -Recurse -Force } }

Describe 'Get-UagAdminSamlSignWarning (0.11.14)' {
    It 'warns when the key is missing' {
        Get-SignWarn @('enable=true', 'entityId=idp.example.test') | Should -Match 'signAuthNRequestWithAdminCert is missing.*Internet interface certificate'
    }
    It 'warns when the value is empty (the module reader drops the line)' {
        Get-SignWarn @('enable=true', 'entityId=idp.example.test', 'signAuthNRequestWithAdminCert=') | Should -Match 'is missing'
    }
    It 'warns when the value is neither true nor false' {
        Get-SignWarn @('enable=true', 'entityId=idp.example.test', 'signAuthNRequestWithAdminCert=yes') | Should -Match 'is neither true nor false'
    }
    It 'warns when a space before = makes the module skip the key' {
        Get-SignWarn @('enable=true', 'entityId=idp.example.test', 'signAuthNRequestWithAdminCert =true') | Should -Match 'is missing'
    }
    It 'is silent for true and for an explicit false, in any letter case' {
        Get-SignWarn @('enable=true', 'entityId=idp.example.test', 'signAuthNRequestWithAdminCert=true') | Should -BeNullOrEmpty
        Get-SignWarn @('enable=true', 'entityId=idp.example.test', 'signAuthNRequestWithAdminCert=TRUE') | Should -BeNullOrEmpty
        Get-SignWarn @('enable=true', 'entityId=idp.example.test', 'signAuthNRequestWithAdminCert=false') | Should -BeNullOrEmpty
    }
    It 'is silent when admin SAML is off or absent' {
        Get-SignWarn @('enable=false', 'entityId=idp.example.test') | Should -BeNullOrEmpty
        Get-UagAdminSamlSignWarning -Ini (ConvertFrom-UagIniLines -Lines @('[General]', 'name=x')) | Should -BeNullOrEmpty
        Get-UagAdminSamlSignWarning -Ini $null | Should -BeNullOrEmpty
    }
}

Describe 'The dry-run plan carries the warning (0.11.14)' {
    BeforeAll {
        function New-Row {
            return [pscustomobject]@{ Line = 2; Fqdn = 'uag1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'x.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = '' }
        }
    }
    It 'lists the warning for an INI turning admin SAML on with no signing key' {
        $plan = Get-UagDeployPlan -Row (New-Row) -IniPath (New-SamlIni @('enable=true', 'entityId=idp.example.test')) -DeployDir $script:Pkg -PackageRelease '26.09'
        @($plan.AllWarnings | Where-Object { $_ -match 'signAuthNRequestWithAdminCert is missing' }).Count | Should -Be 1
    }
    It 'lists no such warning with signAuthNRequestWithAdminCert=true' {
        $plan = Get-UagDeployPlan -Row (New-Row) -IniPath (New-SamlIni @('enable=true', 'entityId=idp.example.test', 'signAuthNRequestWithAdminCert=true')) -DeployDir $script:Pkg -PackageRelease '26.09'
        @($plan.AllWarnings | Where-Object { $_ -match 'signAuthNRequestWithAdminCert' }).Count | Should -Be 0
    }
}
