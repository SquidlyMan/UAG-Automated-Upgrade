# The checks of the project on the authored part of UAG-Automated-Deploy.ps1
# (the lifted Certificate Manager region removed): PSScriptAnalyzer with the
# project settings, the documentation voice. The tool is not part of the
# customer package: there the file skips.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
}
Describe 'Authored code of UAG-Automated-Deploy.ps1' -Skip:(-not (Test-Path (Join-Path $PSScriptRoot '..' 'tools' 'Test-AuthoredCode.ps1'))) {
    It 'is analyzer-clean and free of the relative pronoun outside the lifted region' {
        $findings = @(& (Join-Path $script:RepoRoot 'tools' 'Test-AuthoredCode.ps1') -PassThru -Quiet)
        ($findings | ForEach-Object { "$($_.Check) $($_.Rule) line $($_.Line): $($_.Text)" }) -join "`n" | Should -BeNullOrEmpty
    }
    It 'keeps every lifted block inside one marked region' {
        $text = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'))
        ([regex]::Matches($text, '(?m)^# region Lifted')).Count | Should -Be 1
        ([regex]::Matches($text, '(?m)^# endregion Lifted')).Count | Should -Be 1
    }
}

# The script is edited as part files under src/parts and assembled by
# tools/Join-UagParts.ps1 (0.10.0). The assembled script is what the package
# ships and what every test loads, so the two must be equal. The package has
# no src folder and no tools: there the Describe skips.
Describe 'The part files and the assembled script' -Skip:(-not ((Test-Path (Join-Path $PSScriptRoot '..' 'src' 'parts')) -and (Test-Path (Join-Path $PSScriptRoot '..' 'tools' 'Join-UagParts.ps1')))) {
    It 'are equal: tools/Join-UagParts.ps1 -Check exits 0' {
        $out = @('' | & pwsh -NoLogo -NoProfile -File (Join-Path $script:RepoRoot 'tools' 'Join-UagParts.ps1') -Check 2>&1 | ForEach-Object { "$_" })
        $LASTEXITCODE | Should -Be 0 -Because (($out -join "`n") + ' (edit the part files, then run tools/Join-UagParts.ps1)')
        ($out -join "`n") | Should -Match 'parts and UAG-Automated-Deploy\.ps1 are equal \(\d+ parts\)'
    }
    It 'names every part file in the order list of the assembler and defines no function after the main entry' {
        $parts = @(Get-ChildItem (Join-Path $script:RepoRoot 'src' 'parts') -Filter 'uad-*.ps1' | ForEach-Object BaseName)
        $parts | Should -Contain 'uad-main'; $parts | Should -Contain 'uad-p'; $parts | Should -Contain 'uad-w'
        $tool = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'tools' 'Join-UagParts.ps1'))
        foreach ($p in $parts) { $tool | Should -Match ("'" + [regex]::Escape($p) + "'") -Because "$p.ps1 must be in the order list" }
        # The first statement of uad-main after its function definitions is the main entry the test helper stops at.
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'), [ref]$tokens, [ref]$errors)
        $errors.Count | Should -Be 0
        $entry = @($ast.EndBlock.Statements | Where-Object { $_.Extent.Text -match '^\s*Initialize-UiStyle\b' })[0]
        $entry | Should -Not -BeNullOrEmpty
        $late = @($ast.EndBlock.Statements | Where-Object { $_.Extent.StartLineNumber -gt $entry.Extent.StartLineNumber -and $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] } | ForEach-Object Name)
        $late | Should -BeNullOrEmpty -Because 'a function defined after the main entry is invisible to the unit tests and to the parallel workers'
    }
}
