# UAG-Automated-Deploy.ps1: the Enabled column, -Only before it, the Port and
# the one sanitizer of a name.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    . (Get-ScriptFunctionScriptBlock (Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'))
    Initialize-UiStyle
}

Describe 'Import-UagWorkbook' {
    It 'reads a CSV with the six columns and skips rows without Fqdn and IniFile' {
        $rows = Import-UagWorkbook -Path (Get-FixturePath 'workbook.csv')
        $rows.Count | Should -Be 8
        $rows[0].Name | Should -Be 'UAG1'; $rows[0].Line | Should -Be 2
        $rows[1].Port | Should -Be ''
    }
    It 'reads an .xlsx written with ImportExcel the same way' -Skip:(-not (Get-Module -ListAvailable ImportExcel)) {
        $x = Join-Path ([IO.Path]::GetTempPath()) ("uag-" + [guid]::NewGuid().ToString('n') + '.xlsx')
        try {
            Import-Csv (Get-FixturePath 'workbook.csv') | Export-Excel -Path $x -WorksheetName 'UAGs'
            $rows = Import-UagWorkbook -Path $x -WorksheetName 'UAGs'
            $rows.Count | Should -Be 8
            $rows[0].Enabled | Should -Be 'Y'
        } finally { Remove-Item -LiteralPath $x -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Select-UagRows: Enabled column' {
    BeforeAll { $script:Rows = Import-UagWorkbook -Path (Get-FixturePath 'workbook.csv') }
    It 'selects Y, Yes, TRUE and 1 and leaves N, No, false and 0 out, listed' {
        $s = Select-UagRows -Rows $script:Rows -Quiet
        @($s.Selected | ForEach-Object Name) | Should -Be @('UAG1', 'UAG2', 'UAG3', 'UAG4')
        @($s.LeftOut | ForEach-Object Label) | Should -Be @('UAG5', 'UAG6', 'UAG7', 'UAG8')
        @($s.LeftOut | ForEach-Object Reason) | Should -Be @("Enabled is 'N'", "Enabled is 'No'", "Enabled is 'false'", "Enabled is '0'")
        $s.Errors.Count | Should -Be 0
    }
    It 'reports Done as an error and leaves a blank cell out, listed' {
        $rows = Import-UagWorkbook -Path (Get-FixturePath 'workbook-bad-enabled.csv')
        $s = Select-UagRows -Rows $rows -Quiet
        @($s.Selected | ForEach-Object Name) | Should -Be @('UAG1', 'UAG4')
        $s.Errors.Count | Should -Be 1
        $s.Errors[0] | Should -Match "Enabled 'Done' is not recognized"
        @($s.LeftOut | ForEach-Object Reason) | Should -Be @('Enabled is blank')
        @($s.LeftOut | ForEach-Object Label) | Should -Be @('UAG3')
    }
    It 'reports a missing Enabled column as an error' {
        $rows = Import-UagWorkbook -Path (Get-FixturePath 'workbook-no-enabled.csv')
        $s = Select-UagRows -Rows $rows -Quiet
        $s.Selected.Count | Should -Be 0
        $s.Errors[0] | Should -Match 'no Enabled column'
    }
    It 'applies -Only and -Environment before the Enabled column' {
        $rows = Import-UagWorkbook -Path (Get-FixturePath 'workbook-bad-enabled.csv')
        $s = Select-UagRows -Rows $rows -Only 'UAG1' -Quiet
        @($s.Selected | ForEach-Object Name) | Should -Be @('UAG1')
        $s.Errors.Count | Should -Be 0
        $s.LeftOut.Count | Should -Be 3
        $s2 = Select-UagRows -Rows $script:Rows -Environment 'DR' -Quiet
        @($s2.Selected | ForEach-Object Name) | Should -Be @('UAG3', 'UAG4')
    }
    It 'matches -Only on Name, Fqdn and IniFile with or without .ini' {
        (Select-UagRows -Rows $script:Rows -Only 'uag1.example.test' -Quiet).Selected[0].Name | Should -Be 'UAG1'
        (Select-UagRows -Rows $script:Rows -Only 'good-twonic' -Quiet).Selected[0].Name | Should -Be 'UAG1'
        (Select-UagRows -Rows $script:Rows -Only 'quoted-values.ini' -Quiet).Selected[0].Name | Should -Be 'UAG2'
    }
}

Describe 'Resolve-UagPort' {
    It 'defaults blank to 9443 and accepts an Excel 9443.0' {
        Resolve-UagPort -Text '' | Should -Be 9443
        Resolve-UagPort -Text '9443.0' | Should -Be 9443
        Resolve-UagPort -Text ' 8443 ' | Should -Be 8443
    }
    It 'rejects <Text>' -ForEach @(@{ Text = 'abc' }, @{ Text = '0' }, @{ Text = '70000' }, @{ Text = '9443.6' }) {
        { Resolve-UagPort -Text $Text } | Should -Throw
    }
}

Describe 'ConvertTo-UagFileToken' {
    It 'sanitizes the characters the export replaced and refuses path escapes' {
        ConvertTo-UagFileToken -Value 'UAG:1' | Should -Be 'UAG_1'
        ConvertTo-UagFileToken -Value 'Prod/EU' | Should -Be 'Prod_EU'
        { ConvertTo-UagFileToken -Value '..' } | Should -Throw
        { ConvertTo-UagFileToken -Value '   ' } | Should -Throw
    }
    It 'leaves the lifted Certificate Manager sanitizer of the old name to its own rule' {
        ConvertTo-SafeFileToken -Text 'UAG:1' | Should -Be 'UAG-1'
        ConvertTo-SafeFileToken -Text '   ' | Should -Be 'unnamed'
    }
}
