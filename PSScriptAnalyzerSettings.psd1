@{
    # Project settings for Invoke-ScriptAnalyzer.
    # Excluded on purpose: PSAvoidUsingWriteHost (the script prints its
    # formatted help and run output with Write-Host; color degrades to plain
    # text when redirected) and PSUseSingularNouns (the nouns Settings, Stats,
    # Rows and Lines name the UAG API objects and the workbook rows; the same
    # holds for the function Get-WrappedLines).
    Severity     = @('Error', 'Warning')
    ExcludeRules = @('PSAvoidUsingWriteHost', 'PSUseSingularNouns')
}
