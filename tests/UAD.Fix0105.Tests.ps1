# UAG-Automated-Deploy.ps1 0.10.5: one browser for the whole run is opt-in
# (-SharedBrowserProfile, or -BrowserProfileDir); the default is a browser per
# sign-in. The question after a sign-in has a time limit
# (-SignInAnswerMinutes). A tab open before a sign-in is left alone, and the
# cookies of the appliances leave a kept folder at the end (both proven with a
# real browser in UAD.Fix0104.RealBrowser.Tests.ps1). A resume repeats the INI
# warnings only for rows with a deployment left (end to end in
# UAD.Fix0103.Cycle.Tests.ps1). Nothing here starts a browser or reaches a
# network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    # The defaults of the script scope, as the load left them (before any test sets them).
    $script:LoadedMode = [string]$script:UagSamlProfileMode
    $script:LoadedAnswerMinutes = [int]$script:UagSignInAnswerMinutes
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0105-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Text = [IO.File]::ReadAllText($script:Script)
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'One browser for the whole run is opt-in' {
    It 'the default is a browser per sign-in: no profile of the run, no port open between two sign-ins' {
        $script:LoadedMode | Should -Be 'Fresh'
        $script:UagSamlProfileMode = 'Fresh'; $script:UagSamlProfile = $null; $script:UagSamlProfileOff = ''
        (Get-UagSamlProfileForLogin) | Should -BeNullOrEmpty
        $script:UagSamlProfile | Should -BeNullOrEmpty
    }
    It 'main turns it on for -SharedBrowserProfile and for -BrowserProfileDir, and for nothing else' {
        $script:Text | Should -Match ([regex]::Escape("`$script:UagSamlProfileMode = 'Fresh'; `$script:UagSamlProfileGiven = ''"))
        $script:Text | Should -Match ([regex]::Escape("} elseif (`$SharedBrowserProfile) { `$script:UagSamlProfileMode = 'Run' }"))
        @([regex]::Matches($script:Text, [regex]::Escape("`$script:UagSamlProfileMode = 'Run'"))).Count | Should -Be 1 -Because 'one place alone turns the browser of a run on'
        @([regex]::Matches($script:Text, [regex]::Escape("`$script:UagSamlProfileMode = 'Kept'"))).Count | Should -Be 1
    }
    It 'the two switches come back on a resume as one group with the kept folder, and the run records them' {
        $by = @{}; foreach ($e in $script:UagResumeParameters) { $by[[string]$e.N] = $e }
        $by['SharedBrowserProfile'].K | Should -Be 'Switch'; $by['SharedBrowserProfile'].Group | Should -Be 'BrowserProfile'
        $by['SignInAnswerMinutes'].K | Should -Be 'Int'; [int]$by['SignInAnswerMinutes'].Min | Should -Be 0
        $back = @(Get-UagResumeRestore -Mode 'Cycle' -Recorded ([pscustomobject]@{ SharedBrowserProfile = $true; BrowserProfileDir = ''; FreshBrowserProfile = $false; SignInAnswerMinutes = 0 }) -Bound @() -Current @{})
        @($back | ForEach-Object { [string]$_.Name }) | Should -Contain 'SharedBrowserProfile'
        @($back | ForEach-Object { [string]$_.Name }) | Should -Contain 'SignInAnswerMinutes' -Because 'a run started with no time limit keeps none on its resume'
        # A run folder written by 0.10.4 records neither: its resume signs in with a browser per sign-in.
        $old = @(Get-UagResumeRestore -Mode 'Cycle' -Recorded ([pscustomobject]@{ BrowserProfileDir = ''; FreshBrowserProfile = $false }) -Bound @() -Current @{})
        @($old | ForEach-Object { [string]$_.Name }) | Should -Not -Contain 'SharedBrowserProfile'
        $script:Text | Should -Match 'SharedBrowserProfile = \[bool\]\$SharedBrowserProfile; FreshBrowserProfile = \[bool\]\$FreshBrowserProfile; NoBell = \[bool\]\$NoBell; SignInAnswerMinutes = \[int\]\$SignInAnswerMinutes'
    }
    It 'the script refuses -FreshBrowserProfile with either of the two, before any work' {
        $csv = Join-Path $script:Work 'fleet.csv'
        [IO.File]::WriteAllText($csv, "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode`nuag1-adm.example.test,UAG1,Prod,9443,,Y,SAML`n")
        $noNet = "function global:Invoke-WebRequest { throw 'no network in a test' }`nfunction global:Invoke-RestMethod { throw 'no network in a test' }"
        $base = "-Mode Verify -Workbook '$csv' -OutputRoot '$(Join-Path $script:Work 'out')' -NoGuide -ThrottleLimit 1"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $noNet -Arguments "$base -FreshBrowserProfile -SharedBrowserProfile"
        $r.ExitCode | Should -Not -Be 0
        ($r.Output -replace '\s+', ' ') | Should -Match '-FreshBrowserProfile excludes -SharedBrowserProfile and -BrowserProfileDir'
        Test-Path -LiteralPath (Join-Path $script:Work 'out') | Should -BeFalse -Because 'nothing was started'
    }
}

Describe 'The time limit of the question after a sign-in' {
    It 'is 10 minutes unless the run says otherwise, and the parameter takes 0 for no limit' {
        $script:LoadedAnswerMinutes | Should -Be 10
        $script:Text | Should -Match ([regex]::Escape('[ValidateRange(0, 1440)][int]$SignInAnswerMinutes = 10'))
        $script:Text | Should -Match ([regex]::Escape('$script:UagSignInAnswerMinutes = [int]$SignInAnswerMinutes'))
    }
    It 'the wait answers at once where the console cannot say whether a key waits' {
        if (-not [Console]::IsInputRedirected) { Set-ItResult -Skipped -Because 'the input of this test run is a keyboard'; return }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        (Wait-UagAnswerKey -TimeoutSeconds 600) | Should -BeTrue -Because 'the question is then read as any other'
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 2
    }
}

Describe 'The cookies of the appliances and a kept folder' {
    It 'with no browser to ask nothing is deleted and nothing is thrown' {
        function Invoke-RestMethod { throw 'connection refused' }
        $r = Clear-UagSamlApplianceCookies -Port 4242 -Hosts @('uag1-adm.example.test')
        $r.Deleted | Should -Be 0
        @($r.Left).Count | Should -Be 0
    }
    It 'only a kept folder is cleared, before its browser is asked to end' {
        $close = (Get-Command Close-UagSamlProfile).Definition
        $i = $close.IndexOf('Clear-UagSamlApplianceCookies'); $j = $close.IndexOf('Send-UagBrowserClose')
        $i | Should -BeGreaterThan 0; $j | Should -BeGreaterThan $i
        $close | Should -Match ([regex]::Escape('if ($st.Kept) { try { $cleared = [int](Clear-UagSamlApplianceCookies'))
    }
}

Describe 'A resume and the INI warnings of rows deployed already' {
    It 'main leaves them out by the done-test of the deploy step and says so in one line' {
        $script:Text | Should -Match ([regex]::Escape("Test-UagStepOk -State (Get-UagState -RunDir `$runDir -Name `$r.Name) -Step 'deploy'"))
        $script:Text | Should -Match 'The INI warnings of \$\(\$warningsLeftOut\.Count\) row\(s\) deployed earlier in this run are not repeated'
    }
}
