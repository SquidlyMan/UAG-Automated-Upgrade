
# =============================================================================
#  SECTION L - Fleet loop: in-process or parallel runspaces
# =============================================================================
function Get-UagFunctionText {
    # The text of named functions of this script, read from its own file, so
    # a parallel runspace (which starts empty) can define them. The $script:
    # tables the functions read are passed the same way.
    param([Parameter(Mandatory)][string[]]$Names)
    $path = $script:ScriptPath
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($st in $ast.EndBlock.Statements) {
        if ($st -is [System.Management.Automation.Language.AssignmentStatementAst] -and $st.Left.Extent.Text -like '$script:*') {
            # Literal tables only ($script:Modes, $script:UagSecretKeys, ...); an
            # assignment computed from a parameter or a command belongs to Main.
            $computed = $st.Right.FindAll({ param($a) ($a -is [System.Management.Automation.Language.VariableExpressionAst] -and $a.VariablePath.UserPath -notin @('null', 'true', 'false')) -or $a -is [System.Management.Automation.Language.CommandAst] }, $true)
            if ($computed.Count -eq 0) { $parts.Add($st.Extent.Text) }
            continue
        }
        if ($st -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $st.Name -in $Names) { $parts.Add($st.Extent.Text) }
    }
    return ($parts -join "`n`n")
}

function Invoke-UagFleet {
    # Runs $Worker once per row. ThrottleLimit 1: in this process, in order,
    # prompts work. Above 1: ForEach-Object -Parallel runspaces, each defined
    # from the function text, reads only. The worker returns
    # one object per row with a Lines list, printed in row order after each
    # row ends, so the console never interleaves two appliances.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [Parameter(Mandatory)][scriptblock]$Worker,
          [Parameter(Mandatory)][hashtable]$Context, [int]$ThrottleLimit = 1, [string[]]$FunctionNames = @())
    if ($Rows.Count -eq 0) { return @() }
    if ($ThrottleLimit -le 1 -or $Rows.Count -eq 1) {
        $out = foreach ($r in $Rows) { & $Worker $r $Context }
        return @($out)
    }
    $fnText = Get-UagFunctionText -Names $FunctionNames
    $workerText = $Worker.ToString()
    $secrets = @($script:SecretValues)
    $colorOff = -not ($null -ne (Get-Variable -Name ui -Scope Script -ErrorAction SilentlyContinue) -and [bool]$script:ui['Reset'])
    $results = $Rows | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
        Set-StrictMode -Version 3.0
        $ErrorActionPreference = 'Stop'
        # A runspace starts with PowerShell's defaults: no progress bar here either (uad-head).
        $ProgressPreference = 'SilentlyContinue'
        . ([scriptblock]::Create($using:fnText))
        Initialize-UiStyle -Off:$using:colorOff
        @($using:secrets) | ForEach-Object { Register-Secret $_ }
        $w = [scriptblock]::Create($using:workerText)
        & $w $_ $using:Context
    }
    return @($results)
}
