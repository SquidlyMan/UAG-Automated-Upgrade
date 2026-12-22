# UAG-Automated-Deploy.ps1 0.11.22, what a run does with things it does not control: a child stopped by
# Ctrl+C, the answers of an appliance, the text a terminal reads, the folder of the package on a computer
# several people use. Nothing here reaches a network, an appliance, a vCenter or OVF Tool, and every
# password is made up for the test.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    . $script:OfflineDefault
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix01122r-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = Resolve-TestRealPath $script:Work
    function New-Folder([string]$Name) { $d = Join-Path $script:Work $Name; $null = New-Item -ItemType Directory -Path $d -Force; return $d }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    $script:Esc = [string][char]27
}
AfterAll { if ($script:Work -and (Test-Path -LiteralPath $script:Work)) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue } }

Describe 'A child stopped before its end' {
    It 'its .cfg is deleted and its transcript loses every registered secret' {
        $d = New-Folder 'stopped'
        $cfg = Join-Path $d 'uag1.cfg'; $tr = Join-Path $d 'transcript.log'
        [IO.File]::WriteAllText($cfg, 'rootPassword=Stopped-Child-7!')
        [IO.File]::WriteAllText($tr, "line`nprompt answered Stopped-Child-7!`n")
        $script:SecretValues = [System.Collections.Generic.List[string]]::new(); Register-Secret 'Stopped-Child-7!'
        function Get-UagOmnissaDir { return (Join-Path $script:Work 'stopped') }
        $out = @(Clear-UagStoppedChildFiles -Plan ([pscustomobject]@{ VmName = 'uag1'; Name = 'UAG1' }) -Context @{ DeployDir = $d } -Dir $d -Transcript $tr -SafeVm 'uag1' 6>$null)
        $out.Count | Should -Be 0 -Because 'an object on the output ends the finally of a run being stopped'
        Test-Path -LiteralPath $cfg | Should -BeFalse
        [IO.File]::ReadAllText($tr) | Should -Not -Match 'Stopped-Child-7'
        [IO.File]::ReadAllText($tr) | Should -Match 'prompt answered'
    }
    It 'the cleaning stands in the finally of the launch, for a launch which began and did not end' {
        $f = @((Get-Command Invoke-UagDeployChild).ScriptBlock.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $n.Finally -and $n.Finally.Extent.Text -match 'Clear-UagStoppedChildFiles' }, $true))
        $f.Count | Should -BeGreaterThan 0
    }
}

Describe 'What an appliance may not decide' {
    It 'an export empties the keys of the vSphere target, names them, and keeps the rest' {
        $p = Join-Path (New-Folder 'export') 'a.ini'
        [IO.File]::WriteAllText($p, "[General]`nname=`nsource=https://planted.example.test/x.ova`ntarget=vi://x@planted.example.test/dc/host/c`nds=planted`nip0=192.0.2.10`n[Horizon]`nname=kept`n")
        $r = Complete-UagExportIni -IniPath $p -System ([pscustomobject]@{ dsComplianceOS = $false })
        $t = [IO.File]::ReadAllText($p)
        $t | Should -Match '(?m)^target=\r?$'; $t | Should -Match '(?m)^source=\r?$'; $t | Should -Match '(?m)^ds=\r?$'; $t | Should -Not -Match 'planted'
        $t | Should -Match '(?m)^ip0=192\.0\.2\.10\r?$'; $t | Should -Match '(?m)^name=kept\r?$'
        $r.Foreign | Should -Match '\[General\] source, target, ds, which no appliance should'; $r.Foreign | Should -Not -Match 'planted'
    }
    It 'an export holding one of them is no source of a deployment' {
        $d = New-Folder 'planted'; $p = Join-Path $d 'a.ini'
        [IO.File]::WriteAllText($p, "[General]`nname=`ntarget=vi://x@planted.example.test/dc/host/c`nip0=192.0.2.10`n")
        Get-UagExportIniProblem -IniPath $p -Name 'UAG1' | Should -Match 'names \[General\] target'
        [IO.File]::WriteAllText($p, "[General]`nname=`ntarget=`nip0=192.0.2.10`n")
        Get-UagExportIniProblem -IniPath $p -Name 'UAG1' | Should -BeExactly ''
    }
}

Describe 'The text a terminal reads' {
    It 'loses every sequence and control character but the tab and the line ends' {
        $e = $script:Esc
        ConvertTo-UiPlainText -Text "uag${e}]0;title`a${e}[2K${e}[32m ok" | Should -BeExactly 'uag ok'
        ConvertTo-UiPlainText -Text "a`tb`nc" | Should -BeExactly "a`tb`nc"
        ConvertTo-UiPlainText -Text "z$([char]0x9b)2Kq$([char]8)w" | Should -BeExactly 'zqw'
        ConvertTo-UiPlainText -Text $null | Should -BeNullOrEmpty
    }
    It 'keeps the colors of the script in a table, and no other' {
        $e = $script:Esc
        $was = $script:ui
        try {
            $script:ui = @{ Ok = "$e[92m"; Reset = "$e[0m"; Text = '' }
            ConvertTo-UiPlainText -Text "$e[92myes$e[0m $e[5;1Hx" -KeepColors | Should -BeExactly "$e[92myes$e[0m x"
        } finally { $script:ui = $was }
    }
    It 'the console, the error log and run.log get the clean text' {
        $d = New-Folder 'lines'; $e = $script:Esc
        $lines = @(& { Write-UiText "uag$e[2J name"; Write-UiLine "uag$e[2J line" } 6>&1 | ForEach-Object { "$_" })
        ($lines -join '|') | Should -Not -Match '\[2J'
        Write-UagRunLog -RunDir $d -Text "uag$e[2J logged"
        [IO.File]::ReadAllText((Join-Path $d 'run.log')) | Should -Match 'uag logged'
        $script:ErrorPath = Join-Path $d 'e.log'
        try { Write-ErrorEntry -Message "uag$e[2J failed" -Quiet; [IO.File]::ReadAllText($script:ErrorPath) | Should -Match 'uag failed' } finally { $script:ErrorPath = $null }
    }
}

Describe 'The folder of the package on a computer several people use' {
    It 'a folder of another user this user cannot write into is a problem, one it can write into is not' -Skip:($IsWindows -or [Environment]::UserName -cne 'root') {
        # The tests run as root here, so the folder is given away and the check asked for another user.
        $p = New-Folder 'shared'; & chown nobody $p; & chmod 700 $p
        $t = Get-UagOmnissaDirProblem -Path $p -OnWindows $false -UserName 'second'
        $t | Should -Match "belongs to the user 'nobody', and 'second' cannot write into it"
        $t | Should -Match 'Have .nobody. or an administrator of this computer delete the folder'
        & chmod 777 $p
        Get-UagOmnissaDirProblem -Path $p -OnWindows $false -UserName 'second' | Should -BeExactly ''
        Get-UagOmnissaDirProblem -Path $p -OnWindows $false -UserName 'nobody' | Should -BeExactly ''
    }
    It 'a folder missing, and Windows, are no problem' {
        Get-UagOmnissaDirProblem -Path (Join-Path $script:Work 'none') -OnWindows $false -UserName 'x' | Should -BeExactly ''
        Get-UagOmnissaDirProblem -Path $script:Work -OnWindows $true -UserName 'x' | Should -BeExactly ''
    }
}

Describe 'A run without -SkipCertificateCheck' {
    BeforeAll {
        function New-CertPlan([string]$Name, [string]$Admin) {
            $p = Join-Path (New-Folder "cert-$Name") 'a.ini'
            [IO.File]::WriteAllText($p, "[General]`nname=$Name`n$Admin")
            return [pscustomobject]@{ Name = $Name; Row = [pscustomobject]@{ Line = 2 }; Ini = (ConvertFrom-UagIniLines -Lines ([IO.File]::ReadAllLines($p))) }
        }
    }
    It 'warns for a row whose INI gives the Admin interface no certificate, and for no other' {
        $plans = @((New-CertPlan 'UAG1' ''), (New-CertPlan 'UAG2' "[SSLCertAdmin]`npfxCerts=a.pfx`n"), (New-CertPlan 'UAG3' "[SSLcertAdmin]`npemCerts=`n"))
        $w = @(Get-UagSelfSignedWarnings -Plans $plans -SkipCertificateCheck $false)
        @($w.Row) | Should -Be @('UAG1', 'UAG3'); $w[0].Message | Should -Match 'Add -SkipCertificateCheck, or name a certificate this computer trusts'
        @(Get-UagSelfSignedWarnings -Plans $plans -SkipCertificateCheck $true).Count | Should -Be 0
    }
}

Describe 'An INI written as the guide of Omnissa has it' {
    It 'may name all three networks whatever its deploymentOption: a name is no network adapter, an address is one' {
        function Get-NicErrors([string]$Option, [string]$More) {
            $ini = ConvertFrom-UagIniLines -Lines @("[General]`nname=UAG1`nsource=./euc-unified-access-gateway-26.09.0.0-1_OVF10.ova`ntarget=vi://u%40v@vc.example.test/DC/host/C`nds=D`n$Option`nnetInternet=A`nnetManagementNetwork=B`nnetBackendNetwork=C`nip0=192.0.2.10`nnetmask0=255.255.255.0`ndefaultGateway=192.0.2.1`n$More" -split "`n")
            $r = Test-UagIniPlan -Ini $ini -DeployDir $script:Work
            return @($r.Errors | Where-Object { $_ -match 'NIC|netmask|network' })
        }
        foreach ($o in 'deploymentOption=onenic', '', 'deploymentOption=onenic-large') { @(Get-NicErrors $o '') | Should -BeNullOrEmpty -Because "'$o' with three network names" }
        @(Get-NicErrors 'deploymentOption=twonic' "ip1=198.51.100.10`nnetmask1=255.255.255.0") | Should -BeNullOrEmpty
        (Get-NicErrors 'deploymentOption=onenic' "ip1=198.51.100.10`nnetmask1=255.255.255.0") -join ' ' | Should -Match 'drops the management NIC'
        (Get-NicErrors 'deploymentOption=twonic' "ip1=198.51.100.10`nnetmask1=255.255.255.0`nip2=203.0.113.10`nnetmask2=255.255.255.0") -join ' ' | Should -Match 'drops the third NIC'
    }
}

Describe 'A redirect from https to http' {
    It 'is a redirect by its error id, since the cmdlet gives no response to read: <_>' -ForEach 'InsecureRedirection', 'MaximumRedirectExceeded' {
        $id = $_
        function Invoke-WebRequest {
            throw [System.Management.Automation.ErrorRecord]::new([InvalidOperationException]::new('Operation is not valid due to the current state of the object.'), "$id,Microsoft.PowerShell.Commands.InvokeWebRequestCommand", 'InvalidOperation', $null)
        }
        { Invoke-UagRequest -Method GET -Uri 'https://192.0.2.1:9443/rest/v1/config/settings' } | Should -Throw 'REDIRECT: GET * answered a redirect to an address without encryption (http). A redirect is never success*Nothing was followed.'
        { Invoke-UagSoapRequest -VcHost 'vc.example.test' -Operation 'Login' -BodyXml '<x/>' } | Should -Throw 'REDIRECT: POST * (Login) answered a redirect*'
    }
    It 'any other error without a response keeps its own text' {
        function Invoke-WebRequest { throw [InvalidOperationException]::new('no route') }
        { Invoke-UagRequest -Method GET -Uri 'https://192.0.2.1:9443/x' } | Should -Throw 'GET https://192.0.2.1:9443/x failed: no route'
    }
}
