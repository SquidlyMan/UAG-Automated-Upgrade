# UAG-Automated-Deploy.ps1 0.11.1: UAG 26.09.1 (Omnissa's release notes of UAG
# 26.09.1).
# 1. The release of an OVA name carries its patch level, and check 3 of the
#    verification compares it: 26.09.1 is told from 26.09.0.
# 2. -ExpectRelease takes YY.MM (the release alone) or YY.MM.P.
# 3. The last line of the retirement checklist follows the OVA of the row
#    for CVE-2026-114938.
# 4. The quoting refusal of the dry run names the public issue number and
#    stays a refusal.
# The web cmdlet is shadowed. Nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0111-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Auth = [pscustomobject]@{ Mode = 'Basic'; BaseUri = 'https://uag1-adm.example.test:9443'; Headers = @{ Authorization = 'Basic eDp5' }; SkipCertificateCheck = $false; Token = ''; Credential = $null }
    $script:Running = Get-FixtureText 'xml/stats-running.xml'
    $script:Ova2609  = 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
    $script:Ova26091 = 'euc-unified-access-gateway-26.09.1.0-40481840099_OVF10.ova'
    function script:New-Expected([hashtable]$Over) {
        $e = @{ Release = '26.09'; Services = @('VIEW', 'TUNNEL_GATEWAY'); Quiesce = $false; Ip0 = '192.0.2.30'; HealthCheckUrl = '' }
        foreach ($k in $Over.Keys) { $e[$k] = $Over[$k] }
        return $e
    }
    # The stats of the fixture with another uagVersion.
    function script:Get-Stats([string]$Version) { return $script:Running.Replace('<uagVersion>26.09.0</uagVersion>', "<uagVersion>$Version</uagVersion>") }
    function script:New-Plan([string]$Source) {
        return [pscustomobject]@{ Name = 'UAG1'; VmName = 'UAG1-NEW'; Ip0 = '192.0.2.30'; Ip1 = '198.51.100.30'; Source = $Source }
    }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'The release of an OVA name' {
    It 'reads the patch level next to the release' {
        $r = Get-UagOvaRelease -Source "./ova/$($script:Ova26091)"
        $r.Text | Should -Be '26.09'
        $r.Number | Should -Be 2609
        $r.Patch | Should -Be 1
        $r.Full | Should -Be '26.09.1'
        $g = Get-UagOvaRelease -Source $script:Ova2609
        $g.Text | Should -Be '26.09'; $g.Patch | Should -Be 0; $g.Full | Should -Be '26.09.0'
        (Get-UagOvaRelease -Source 'euc-unified-access-gateway-25.12.1.0-1_OVF10.ova').Full | Should -Be '25.12.1'
        Get-UagOvaRelease -Source 'my-uag.ova' | Should -BeNullOrEmpty
        Get-UagOvaRelease -Source 'euc-unified-access-gateway-26.09.ova' | Should -BeNullOrEmpty -Because 'a name with two figures only is no release of an OVA'
    }
    It 'returns nothing for an empty source, under the error mode of the script (an INI kept with no source line)' {
        $ErrorActionPreference = 'Stop'
        { Get-UagOvaRelease -Source '' } | Should -Not -Throw
        Get-UagOvaRelease -Source '' | Should -BeNullOrEmpty
        Get-UagOvaRelease -Source '   ' | Should -BeNullOrEmpty
    }
    It 'says whether a release is a given patch level or later, and never for a release it cannot read' {
        Test-UagOvaReleaseAtLeast -Release (Get-UagOvaRelease -Source $script:Ova26091) -Number 2609 -Patch 1 | Should -BeTrue
        Test-UagOvaReleaseAtLeast -Release (Get-UagOvaRelease -Source $script:Ova2609) -Number 2609 -Patch 1 | Should -BeFalse
        Test-UagOvaReleaseAtLeast -Release (Get-UagOvaRelease -Source 'euc-unified-access-gateway-26.09.2.0-1_OVF10.ova') -Number 2609 -Patch 1 | Should -BeTrue
        Test-UagOvaReleaseAtLeast -Release (Get-UagOvaRelease -Source 'euc-unified-access-gateway-26.12.0.0-1_OVF10.ova') -Number 2609 -Patch 1 | Should -BeTrue
        Test-UagOvaReleaseAtLeast -Release (Get-UagOvaRelease -Source 'euc-unified-access-gateway-26.06.3.0-1_OVF10.ova') -Number 2609 -Patch 1 | Should -BeFalse
        Test-UagOvaReleaseAtLeast -Release $null -Number 2609 -Patch 1 | Should -BeFalse
    }
    It 'stops the IdP metadata repair rule at 26.09.0: an OVA of 26.09.1 takes a CA:TRUE certificate (0.11.17)' {
        # UAG-14582 is listed as resolved in 26.09.1, and an appliance of 26.09.1 took the original metadata in place
        # (seen live); the rule reads the patch level since 0.11.17. A release read without it (YY.MM) is patch 0.
        Test-UagIdpRepairRelease -Release (Get-UagOvaRelease -Source $script:Ova26091).Full | Should -BeFalse
        Test-UagIdpRepairRelease -Release '26.09.1' | Should -BeFalse
        Test-UagIdpRepairRelease -Release (Get-UagOvaRelease -Source $script:Ova2609).Full | Should -BeTrue
        Test-UagIdpRepairRelease -Release (Get-UagOvaRelease -Source $script:Ova26091).Text | Should -BeTrue -Because 'YY.MM alone reads as patch 0'
    }
}

Describe 'The expectation of a verification' {
    It 'takes the release of the OVA named in the INI with its patch level' {
        $ini = Join-Path $script:Work 'p1.ini'
        [IO.File]::WriteAllText($ini, "[General]`nname=UAG1-NEW`nsource=./$($script:Ova26091)`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n")
        $e = Get-UagVerifyExpectation -Settings ([pscustomobject]@{}) -IniPath $ini
        $e.Expected.Release | Should -Be '26.09.1'
        $e.Line | Should -Match 'release 26\.09\.1;'
        # -ExpectRelease still wins, in either form.
        (Get-UagVerifyExpectation -Settings ([pscustomobject]@{}) -IniPath $ini -ExpectRelease '26.09').Expected.Release | Should -Be '26.09'
        (Get-UagVerifyExpectation -Settings ([pscustomobject]@{}) -IniPath '' -ExpectRelease '26.09.1').Expected.Release | Should -Be '26.09.1'
    }
    It 'has no release for an INI with no source line, where it failed on a binding error until 0.11.0' {
        # The INI of the guide's section 4.3: kept across releases, the OVA named by -OvaPath.
        $ErrorActionPreference = 'Stop'
        $ini = Join-Path $script:Work 'nosource.ini'
        [IO.File]::WriteAllText($ini, "[General]`nname=UAG1-NEW`nsource=`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n")
        $e = $null
        { $script:E0 = Get-UagVerifyExpectation -Settings ([pscustomobject]@{}) -IniPath $ini } | Should -Not -Throw
        $e = $script:E0
        [string]$e.Expected.Release | Should -Be ''
        $e.Line | Should -Match 'release unknown;'
        @($e.Expected.Services) | Should -Be @('VIEW')
        # -ExpectRelease gives such a row its release, as the help says.
        (Get-UagVerifyExpectation -Settings ([pscustomobject]@{}) -IniPath $ini -ExpectRelease '26.09.1').Expected.Release | Should -Be '26.09.1'
    }
}

Describe 'Check 3: the release of the appliance against the release expected' {
    BeforeEach {
        $script:StatsNow = $script:Running
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
            if ("$Uri" -match 'monitor/stats$') { return (New-StubResponse -ContentType 'application/xml' -Content $script:StatsNow) }
            if ("$Uri" -match 'config/system$') { return (New-StubResponse -Content '{"uagName":"UAG1","quiesceMode":false}') }
            if ("$Uri" -match 'favicon') { return (New-StubResponse -ContentType 'image/x-icon' -Content 'ico') }
            throw "STUB: unexpected $Method $Uri" }
        $script:Dir = Join-Path $script:Work ([guid]::NewGuid().ToString('n'))
        function script:Get-Check3([string]$Live, [string]$Want) {
            $script:StatsNow = Get-Stats $Live
            $r = Test-UagDeployed -Auth $script:Auth -Dir (Join-Path $script:Work ([guid]::NewGuid().ToString('n'))) -Expected (New-Expected @{ Release = $Want }) -PollSeconds 0
            return ($r.Checks | Where-Object Number -eq 3)
        }
    }
    It 'passes when the appliance reports the patch release of the OVA' {
        $c = Get-Check3 '26.09.1' '26.09.1'
        $c.Result | Should -Be 'ok'
        $c.Detail | Should -Be 'uagVersion 26.09.1 is release 26.09.1'
    }
    It 'fails when the appliance is the release before the patch: 26.09.0 is not 26.09.1' {
        $c = Get-Check3 '26.09.0' '26.09.1'
        $c.Result | Should -Be 'failed'
        $c.Detail | Should -Be "uagVersion '26.09.0' is not 26.09.1: the release is the one expected and its patch level is not (patch 0, expected 1)"
    }
    It 'fails the other way round too: a 26.09.1 appliance is not the 26.09.0 OVA of the row' {
        $c = Get-Check3 '26.09.1' '26.09.0'
        $c.Result | Should -Be 'failed'
        $c.Detail | Should -Match 'patch 1, expected 0'
    }
    It 'counts a uagVersion with no third number as patch 0' {
        (Get-Check3 '25.03' '25.03.0').Result | Should -Be 'ok'
        (Get-Check3 '25.03' '25.03.1').Result | Should -Be 'failed'
    }
    It 'compares the release alone for an expectation written YY.MM, as before' {
        $c = Get-Check3 '26.09.1' '26.09'
        $c.Result | Should -Be 'ok'
        $c.Detail | Should -Be 'uagVersion 26.09.1 is release 26.09'
        (Get-Check3 '26.09.0' '26.09').Result | Should -Be 'ok'
    }
    It 'still names another release plainly' {
        $c = Get-Check3 '26.06.0' '26.09.1'
        $c.Result | Should -Be 'failed'
        $c.Detail | Should -Be "uagVersion '26.06.0' is not release 26.09.1"
    }
}

Describe '-ExpectRelease' {
    BeforeAll {
        $script:Csv = Join-Path $script:Work 'uags.csv'
        [IO.File]::WriteAllText($script:Csv, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,,Y`n")
        function script:Invoke-Verify([string]$Release) {
            $out = Join-Path $script:Work ("out-" + [guid]::NewGuid().ToString('n'))
            $o = & pwsh -NoProfile -NoLogo -File $script:Script -Mode Verify -Workbook $script:Csv -OutputRoot $out -ExpectRelease $Release -NoColor -NoGuide -ThrottleLimit 1 2>&1
            return [pscustomobject]@{ Text = (@($o | ForEach-Object { "$_" }) -join "`n"); Code = $LASTEXITCODE; Out = $out }
        }
    }
    It 'refuses a value which is neither YY.MM nor YY.MM.P, before any work' {
        foreach ($bad in '26.9', '2609', '26.09.x', '26.09.1.0') {
            $r = Invoke-Verify $bad
            $r.Text | Should -Match ([regex]::Escape("-ExpectRelease '$bad' is not YY.MM or YY.MM.P")) -Because "'$bad' is no release"
            Test-Path -LiteralPath (Join-Path $r.Out 'runs') | Should -BeFalse -Because 'nothing is written for a refused parameter'
        }
    }
    It 'takes a patch release: the dry run of a Verify goes through' {
        # A dry run: the plan is printed and no appliance is contacted.
        $r = Invoke-Verify '26.09.1'
        $r.Text | Should -Not -Match 'is not YY\.MM'
        $r.Text | Should -Match 'UAG1'
    }
}

Describe 'The last line of the retirement checklist and the OVA of the row' {
    It 'says the script of the article is for the releases before 26.09.1 when the OVA is 26.09.1 or later' {
        $l = Get-UagWorkaroundChecklistLine -Number 7 -NewVm 'UAG1-NEW' -OvaRelease (Get-UagOvaRelease -Source $script:Ova26091)
        $l | Should -Match '^  7\. Security workarounds are not carried over: a new appliance holds what its OVA holds, so a workaround applied from the console of the old appliance is not in UAG1-NEW\. '
        $l | Should -Match 'For CVE-2026-114938 the OVA of this row is release 26\.09\.1: the release notes of 26\.09\.1 say its OpenJDK update addresses the issue, so the script of Omnissa KB 6001933 is for the releases before it\.'
        $l | Should -Match 'Apply any other workaround the old appliance carried to UAG1-NEW, one appliance of a load-balanced pair at a time'
        $l | Should -Not -Match 'for example the script'
        (Get-UagWorkaroundChecklistLine -Number 6 -NewVm 'X' -OvaRelease (Get-UagOvaRelease -Source 'euc-unified-access-gateway-26.12.0.0-1_OVF10.ova')) | Should -Match 'the OVA of this row is release 26\.12\.0'
    }
    It 'names the script, and the release with the fix, for an older OVA and for one whose release cannot be read' {
        foreach ($rel in @((Get-UagOvaRelease -Source $script:Ova2609), $null)) {
            $l = Get-UagWorkaroundChecklistLine -Number 7 -NewVm 'UAG1-NEW' -OvaRelease $rel
            $l | Should -Match 'is not in UAG1-NEW \(for example the script of Omnissa KB 6001933 for CVE-2026-114938, for every release before 26\.09\.1, whose release notes list the fix\)\. Apply it to UAG1-NEW, one appliance of a load-balanced pair at a time'
            $l | Should -Not -Match 'the OVA of this row is release'
        }
        # With no -OvaRelease at all the line is the one for an unknown release.
        (Get-UagWorkaroundChecklistLine -Number 7 -NewVm 'UAG1-NEW') | Should -Match 'for every release before 26\.09\.1'
    }
    It 'reaches both checklists from the OVA of the plan' {
        $side = @(Get-UagRetirementChecklist -Plan (New-Plan "./$($script:Ova26091)") -OldIdentity $null -OldFqdn 'old1.example.test')
        $side[-1] | Should -Match '^  7\. Security workarounds are not carried over.*the OVA of this row is release 26\.09\.1'
        $inPlace = @(Get-UagRetirementChecklist -Plan (New-Plan "./$($script:Ova26091)") -OldIdentity $null -OldFqdn 'old1.example.test' -InPlace -OldVmName 'UAG1-OLD')
        $inPlace[-1] | Should -Match '^  6\. Security workarounds are not carried over.*the OVA of this row is release 26\.09\.1'
        $old = @(Get-UagRetirementChecklist -Plan (New-Plan "./$($script:Ova2609)") -OldIdentity $null -OldFqdn 'old1.example.test')
        $old[-1] | Should -Match 'for every release before 26\.09\.1'
        # A plan with no source at all (a stand-in of an older test) still gets the line.
        $none = @(Get-UagRetirementChecklist -Plan ([pscustomobject]@{ Name = 'UAG1'; VmName = 'UAG1-NEW'; Ip0 = '192.0.2.30'; Ip1 = '' }) -OldIdentity $null -OldFqdn 'old1.example.test')
        $none[-1] | Should -Match 'for every release before 26\.09\.1'
    }
}

Describe 'The quoting refusal of the dry run' {
    It 'stays a refusal for every release and names the public issue number' {
        $ini = Join-Path $script:Work 'quoted.ini'
        [IO.File]::WriteAllText($ini, "[General]`nname=UAG1-NEW`nsource=./$($script:Ova26091)`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=onenic`nip0=192.0.2.30`nsecurityHeaders=`"X-Frame-Options:SAMEORIGIN;`"`n")
        $lint = Get-UagIniLint -Path $ini
        $hit = @($lint.Errors | Where-Object { $_ -match 'securityHeaders is wrapped in double quotes' })
        $hit.Count | Should -Be 1
        $hit[0] | Should -Match 'UAG-14474 in the release notes of Omnissa, listed as resolved in 26\.09\.1, not proven with this script yet\)\. Remove the quotes\.$'
    }
}
