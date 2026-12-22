# Offline stand-in for Omnissa's uagdeploy.ps1: same parameter block, prints
# what it received (never the passwords), writes log-<name>.txt and a .cfg,
# and ends like the real script (success line, exit 0; bare Exit on error).
param([string]$iniFile = "uag.ini", [string] $rootPwd, [string] $adminPwd, [switch] $disableVerification, [switch] $noSSLVerify, [string] $ceipEnabled,
       [string] $awAPIServerPwd, [string] $awTunnelGatewayAPIServerPwd, [string] $awCGAPIServerPwd, [string] $awSEGAPIServerPwd,
       [string] $newAdminUserPwd)
$name = (Get-Content $iniFile | Where-Object { $_ -match '^name=(.+)$' } | ForEach-Object { $Matches[1] } | Select-Object -First 1)
$target = (Get-Content $iniFile | Where-Object { $_ -match '^target=(.+)$' } | ForEach-Object { $Matches[1] } | Select-Object -First 1)
Write-Host "FAKE uagdeploy: ini=$iniFile ceipEnabled=$ceipEnabled rootPwdLen=$($rootPwd.Length) adminPwdLen=$($adminPwd.Length) awTG=$([bool]$awTunnelGatewayAPIServerPwd) cwd=$((Get-Location).Path)"
Write-Host "FAKE uagdeploy: targetHasPassword=$([bool]($target -match '^vi://[^/]*:[^/@]*@'))"
Write-Host "RAW TARGET: $target"
# The stock switch of uagdeploy.ps1 26.09 (line 17), handed to ovftool as --noSSLVerify.
Write-Host "FAKE uagdeploy: noSSLVerify=$([bool]$noSSLVerify)"
# 0.11.8: the other stock parameter the suite may pass; of -newAdminUserPwd the user names only, never a password.
Write-Host "FAKE uagdeploy: newAdminUsers=$((@($newAdminUserPwd.Split(';') | Where-Object { $_ } | ForEach-Object { $_.Split(':')[0] })) -join ',') newAdminUserPwdParts=$(@($newAdminUserPwd.Split(';') | Where-Object { $_ -match '^[^:]+:.+$' }).Count)"
if ($ceipEnabled -eq $false) { Write-Host "would add --prop:ceipEnabled=False" }
Set-Content -Path "log-$name.txt" -Value "ovftool log for $name"
$dir = if ($env:OS -like 'win*') { Join-Path $env:APPDATA 'Omnissa' } else { '/tmp/Omnissa' }
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Set-Content -Path (Join-Path $dir "$name.cfg") -Value '{"fake":"settings"}'
# UAG_FAKE_SLEEP_SECONDS (tests only): the
# seconds an "upload" takes, so two children of a block overlap in a test.
if ($env:UAG_FAKE_SLEEP_SECONDS) { Start-Sleep -Seconds ([int]$env:UAG_FAKE_SLEEP_SECONDS) }
if ($name -eq 'UAGFAIL') { Write-Host "Error: ds missing" -ForegroundColor Red; Exit }
Write-Host "UAG virtual appliance $name deployed successfully"
