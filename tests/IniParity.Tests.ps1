# The INI reader of the script must equal Omnissa's ImportIni (uagdeploy.psm1
# 26.09) on every fixture. The module is never imported; its function is
# lifted from the file by the parser.
BeforeDiscovery {
    # Omnissa's module is no part of the customer package: without a copy in
    # Reference/uagdeploy-2609/ the parity tests skip.
    $script:HasModule = Test-Path (Join-Path $PSScriptRoot '..' 'Reference' 'uagdeploy-2609' 'uagdeploy.psm1')
}
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    . (Get-ScriptFunctionScriptBlock (Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'))
    if (Test-Path (Join-Path $script:RepoRoot 'Reference' 'uagdeploy-2609' 'uagdeploy.psm1')) { . (Get-PsmFunctionScriptBlock -Name 'ImportIni') }
    function ConvertTo-FlatIni {
        param($Ini)
        $out = [System.Collections.Generic.List[string]]::new()
        foreach ($s in ($Ini.Keys | Sort-Object)) {
            foreach ($k in ($Ini[$s].Keys | Sort-Object)) { $out.Add("[$s] $k=$($Ini[$s][$k])") }
        }
        return ($out -join "`n")
    }
}

Describe 'ConvertFrom-UagDeployIni equals ImportIni' -Skip:(-not $script:HasModule) {
    It 'on <Name>' -ForEach @(
        Get-ChildItem (Join-Path $PSScriptRoot 'fixtures' 'ini') -Filter '*.ini' | Where-Object { $_.Name -ne 'header-forms.ini' } | ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } }
    ) {
        $ours = ConvertFrom-UagDeployIni -file $Path
        $theirs = ImportIni -file $Path
        (ConvertTo-FlatIni $ours) | Should -BeExactly (ConvertTo-FlatIni $theirs)
    }
    It 'reads the parser forms the way the module does' {
        $ini = ConvertFrom-UagDeployIni -file (Get-FixturePath 'ini/parser-forms.ini')
        $ini.General.ContainsKey('ds') | Should -BeFalse        # 'ds =DS1' dropped
        $ini.General.source | Should -Be './old.ova'            # ';source=' is live data, last wins
        $ini.General.name | Should -Be 'UAG8'                    # 'name = UAG9' dropped; 'foo.name=UAG8' is read as name=
        $ini.General.key | Should -Be 'value'                    # 'my key=value' -> key
        $ini.General.ContainsKey('empty') | Should -BeFalse     # 'empty=' dropped
    }
    It 'both fail on a key before the first header' {
        $p = Get-FixturePath 'ini/header-forms.ini'
        { $null = ConvertFrom-UagDeployIni -file $p } | Should -Throw
        { $null = ImportIni -file $p } | Should -Throw
    }
    It 'both keep double quotes (UAG-14474) and read a BOM/CRLF file' {
        $q = ConvertFrom-UagDeployIni -file (Get-FixturePath 'ini/quoted-values.ini')
        $q.General.securityHeaders | Should -Be '"X-Frame-Options:SAMEORIGIN; X-XSS-Protection:1"'
        (ImportIni -file (Get-FixturePath 'ini/quoted-values.ini')).General.securityHeaders | Should -Be $q.General.securityHeaders
        $b = ConvertFrom-UagDeployIni -file (Get-FixturePath 'ini/bom-crlf.ini')
        $b.General.name | Should -Be 'UAGBOM'
    }
}
