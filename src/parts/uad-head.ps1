<#
.SYNOPSIS
    UAG-Automated-Deploy.ps1: one script for the upgrade cycle of a fleet of
    Omnissa Unified Access Gateway appliances, driven by one workbook: export,
    deploy, verify, import, with resumable runs. Run with -Help for the full,
    formatted help. This version ships Export in full (the lifted
    Certificate Manager backup: deployable INI with side files, public
    certificates, SAML metadata), Verify (the seven checks behind "deployed"),
    Import (the aggregate plus the side objects the aggregate omits, each read
    back), Deploy (Omnissa's uagdeploy.ps1 per INI after a dry run, then the
    verification of the new appliance), Cycle (block by block: export the old
    appliances, deploy and verify the new ones, import, verify again, cut over
    by quiesce) and the SAML browser login lifted from the Certificate Manager.
.DESCRIPTION
    Every REST call refuses redirects and checks the body before it is used;
    the password goes to each appliance once (JWT); every run leaves a
    manifest, a state file per appliance and a results file. Started with no
    parameter on a console, the script asks for what it needs, one question
    at a time, and shows the same run as one command line.
.NOTES
    Version 0.11.22 (2026-12-22): the packaged suite; the cycle in blocks;
    guided input, placement discovery and the rename of the old VM.
    CHANGELOG.md next to the script. MIT License, copyright (c) 2026 Dean
    Flaming and contributors: LICENSE next to the script.
#>
#Requires -Version 7.3
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(ParameterSetName = 'Run')][string]$Mode,
    [Parameter(ParameterSetName = 'Run')][string]$Workbook,
    [Parameter(ParameterSetName = 'Run')][string]$WorksheetName = 'UAGs',
    [Parameter(ParameterSetName = 'Run')][string]$OutputRoot = $(if ($HOME) { Join-Path $HOME 'UAG-Automation' } else { '' }),
    [Parameter(ParameterSetName = 'Run')][string[]]$Only,
    [Parameter(ParameterSetName = 'Run')][switch]$Pick,
    [Parameter(ParameterSetName = 'Run')][string[]]$Environment,
    [Parameter(ParameterSetName = 'Run')][string]$Resume,
    [Parameter(ParameterSetName = 'Run')][pscredential]$Credential,
    [Parameter(ParameterSetName = 'Run')][string]$SecretName,
    [Parameter(ParameterSetName = 'Run')][switch]$ShowSecretNames,
    [Parameter(ParameterSetName = 'Run')][switch]$SkipCertificateCheck,
    [Parameter(ParameterSetName = 'Run')][string]$Browser,
    [Parameter(ParameterSetName = 'Run')][string]$BrowserProfileDir,
    [Parameter(ParameterSetName = 'Run')][switch]$SharedBrowserProfile,
    [Parameter(ParameterSetName = 'Run')][switch]$FreshBrowserProfile,
    [Parameter(ParameterSetName = 'Run')][switch]$NoBell,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(0, 1440)][int]$SignInAnswerMinutes = 10,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(1, 16)][int]$ThrottleLimit = 4,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(5, 600)][int]$TimeoutSec = 120,
    [Parameter(ParameterSetName = 'Run')][switch]$NoIni,
    [Parameter(ParameterSetName = 'Run')][switch]$Redact,
    [Parameter(ParameterSetName = 'Run')][switch]$AdminUIINI,
    [Parameter(ParameterSetName = 'Run')][switch]$NoCertificates,
    [Parameter(ParameterSetName = 'Run')][switch]$NoSamlMetadata,
    [Parameter(ParameterSetName = 'Run')][string]$SamlSpHostName,
    [Parameter(ParameterSetName = 'Run')][string]$IniFolder,
    [Parameter(ParameterSetName = 'Run')][string]$ExpectRelease,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(1, 120)][int]$VerifyPollSeconds = 10,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(0, 60)][int]$ServiceWaitMinutes = 10,
    [Parameter(ParameterSetName = 'Run')][string]$JsonFolder,
    [Parameter(ParameterSetName = 'Run')][string]$FromRun,
    [Parameter(ParameterSetName = 'Run')][switch]$TestConnection,
    [Parameter(ParameterSetName = 'Run')][switch]$ContinueOnError,
    [Parameter(ParameterSetName = 'Run')][switch]$AllowNewest,
    [Parameter(ParameterSetName = 'Run')][switch]$ClearQuiesceMode,
    [Parameter(ParameterSetName = 'Run')][switch]$AllowAdminSamlChange,
    [Parameter(ParameterSetName = 'Run')][switch]$RepairIdpMetadata,
    [Parameter(ParameterSetName = 'Run')][switch]$AllowCrossAppliance,
    [Parameter(ParameterSetName = 'Run')][switch]$NoSideObjects,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(0, 60)][int]$SettleTimeoutMinutes = 10,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(1, 10)][int]$SettleStableCount = 2,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(5, 120)][int]$SettlePollSeconds = 10,
    [Parameter(ParameterSetName = 'Run')][string]$UagDeployScript,
    [Parameter(ParameterSetName = 'Run')][string]$PackageRelease,
    [Parameter(ParameterSetName = 'Run')][securestring]$RootPassword,
    [Parameter(ParameterSetName = 'Run')][securestring]$AdminPassword,
    [Parameter(ParameterSetName = 'Run')][string]$RootSecretName,
    [Parameter(ParameterSetName = 'Run')][string]$AdminSecretName,
    # 0.11.9: [object], so a value of another kind is refused by the
    # script without its value (PowerShell's binding error repeated a string given here).
    [Parameter(ParameterSetName = 'Run')][object]$AdminUserSecretName,
    [Parameter(ParameterSetName = 'Run')][hashtable]$UemPassword,
    [Parameter(ParameterSetName = 'Run')][pscredential]$VCenterCredential,
    [Parameter(ParameterSetName = 'Run')][hashtable]$VCenterCredentialByHost,
    [Parameter(ParameterSetName = 'Run')][string]$OvfToolPath,
    [Parameter(ParameterSetName = 'Run')][switch]$VerifyOva,
    [Parameter(ParameterSetName = 'Run')][switch]$AllowOverwrite,
    [Parameter(ParameterSetName = 'Run')][switch]$AllowAddressInUse,
    [Parameter(ParameterSetName = 'Run')][switch]$AllowPasswordInTarget,
    [Parameter(ParameterSetName = 'Run')][switch]$NoVCenterCheck,
    [Parameter(ParameterSetName = 'Run')][switch]$NoAddressProbe,
    [Parameter(ParameterSetName = 'Run')][switch]$OvfToolPrompts,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(5, 600)][int]$ChildTimeoutMinutes = 120,
    [Parameter(ParameterSetName = 'Run')][switch]$AllowChildPrompts,
    [Parameter(ParameterSetName = 'Run')][ValidateSet('Seq', 'Finish')][string]$TailOrder = 'Seq',
    [Parameter(ParameterSetName = 'Run')][ValidateRange(1, 120)][int]$BootTimeoutMinutes = 20,
    [Parameter(ParameterSetName = 'Run')][switch]$ImportAfterDeploy,
    [Parameter(ParameterSetName = 'Run')][switch]$ManualCutover,
    [Parameter(ParameterSetName = 'Run')][switch]$IntoService,
    [Parameter(ParameterSetName = 'Run')][switch]$StayQuiesced,
    [Parameter(ParameterSetName = 'Run')][switch]$InService,
    [Parameter(ParameterSetName = 'Run')][switch]$RetireOld,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(30, 900)][int]$CutoverWaitSeconds = 300,
    [Parameter(ParameterSetName = 'Run')][switch]$InPlace,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(30, 900)][int]$ShutdownWaitSeconds = 180,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(0, 3600)][int]$DrainSeconds = 0,
    [Parameter(ParameterSetName = 'Run')][string]$OvaPath,
    [Parameter(ParameterSetName = 'Run')][string]$BaselineFolder,
    [Parameter(ParameterSetName = 'Run')][switch]$SaveBaseline,
    [Parameter(ParameterSetName = 'Run')][string]$VCenter,
    [Parameter(ParameterSetName = 'Run')][string]$DatacenterFolder,
    [Parameter(ParameterSetName = 'Run')][switch]$NoPlacementDiscovery,
    [Parameter(ParameterSetName = 'Run')][switch]$RenameOld,
    [Parameter(ParameterSetName = 'Run')][string]$OldVmSuffix = '-old',
    [Parameter(ParameterSetName = 'Run')][switch]$ForcePowerOff,
    [Parameter(ParameterSetName = 'Run')][switch]$VerifyVCenterCertificate,
    [Parameter(ParameterSetName = 'Run')][hashtable]$IntelligenceCredentials,
    [Parameter(ParameterSetName = 'Run')][switch]$NoIntelligence,
    [Parameter(ParameterSetName = 'Run')][switch]$Guide,
    [Parameter(ParameterSetName = 'Run')][switch]$NoGuide,
    [Parameter(ParameterSetName = 'Run')][switch]$Apply,
    [Parameter(ParameterSetName = 'Run')][switch]$Force,
    [Parameter(ParameterSetName = 'Run')][string]$AuditLog,
    [Parameter(ParameterSetName = 'Run')][string]$ErrorLog,
    [Parameter(ParameterSetName = 'Run')][switch]$NoConsoleLog,
    [Parameter(ParameterSetName = 'Run')][string]$SettingsFile,
    [Parameter(ParameterSetName = 'Run')][switch]$NoSettingsFile,
    [switch]$NoColor,
    [Parameter(ParameterSetName = 'Help')][switch]$Help
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
# PowerShell's own progress bars are off for the whole run. The lifted
# browser login removes its temporary browser profile with Remove-Item
# -Recurse, and PowerShell 7.4 and later draw a progress bar for it: in a
# live run two stale lines of it stayed on the console ('Removed 480 of 479
# files ...'). The variable is set here, in the script's own scope, before
# any function is defined: every function the script calls reads it from
# this scope, the lifted ones included. OVF Tool's progress lines relayed
# from a child are plain text of the child, not progress records, and are
# shown as before (Write-UagChildOutput).
$ProgressPreference = 'SilentlyContinue'
$script:Version    = '0.11.22'
$script:ScriptName = 'UAG-Automated-Deploy.ps1'
$script:Phase      = 5
$script:Modes      = @{ Export = 0; Verify = 1; Import = 2; Deploy = 3; Cycle = 4 }
$script:ScriptPath = $PSCommandPath
$script:RequestTimeout = 120
# The certificate of vCenter (0.10.0): the script's own vCenter calls skip the check unless
# -VerifyVCenterCertificate; -SkipCertificateCheck governs the calls to the
# appliances only. Main sets the flag from the switch before any vCenter call.
$script:VcSkipCert = $true
# -NoGuide (0.10.0): $true when no guided question may be asked, whatever the
# console. Main sets it; Test-UagGuide and the hard power-off question of
# Stop-UagVCenterVm read it.
$script:UagNoGuide = $false
# Shared state of the lifted Certificate Manager blocks (section E): one
# appliance session per runspace, one backup stamp per run, the buffered log.
$script:_runStamp     = ''
$script:UagLiftedAuth = $null
$script:UagLiftedLog  = $null
# The lifted SAML browser login (section D) reads the Certificate Manager's
# script variables; Get-UagSamlSession sets the three host ones per call.
$script:_cookieAuthHdrs = $null
$script:_cdpId  = 0
$script:_cdpWs  = $null
$script:_wdPort = 19844
$script:UagHost   = ''
$script:AdminPort = 9443
$script:baseUrl   = ''
$script:UagSamlSessions = @{}
$script:UagNewSamlSessions = @{}   # Name -> the browser session on a replacement whose admin SAML is on (one per replacement, 0.7.2)
$script:UagNewAdminCredential = $null   # the admin of the deployment, for the sign-ins to new appliances (0.10.4: asked late when a resume had no need to ask)
$script:UagNewAdminDeclined = $false    # the late question was left empty: not asked again in this run
$script:UagNewAdminSecretName = ''      # 0.11.6: an admin vault name a resume took back and left unread, read by the late sign-in first
$script:UagNewAdminSecretFailed = ''    # 0.11.6: the name of such a secret this computer could not read, for the text of the row it fails
# The between-polls hook:
# $null except while Invoke-UagCycleBlock runs a blocking stage with children
# in separate windows; then a scriptblock collecting the exited children of
# the block (their verdict, state write, result row and, in place, the
# restore of a failed row's old VM). Every authored waiting loop calls
# Invoke-UagBetweenPolls once per pass, right before its sleep. The block
# state the hook reads lives in $script:UagCycleBlockState: a closure would
# run in its own module scope and would not see the script's functions.
$script:UagBetweenPolls = $null
$script:UagCycleBlockState = $null
# 0.11.7: set by Test-UagKeptVms to
# its detail when a VM kept outside the folder of a new VM is gone after a child;
# from then on no launch and no shutdown of this run takes place. $null at the
# start of every run.
$script:UagLaunchStop = $null
# 0.11.7: set by main on a resume whose run folder holds a step
# untouched failed or skipped (Get-UagNameRuleClosedReason); while it is set every
# name is judged on the whole vCenter (Get-UagLaunchNameScope), as through 0.11.6.
$script:UagNameRuleClosed = ''
# A resumed row with child.pid 0 (the run stopped between the launch and the pid
# write): its transcript counts as still being written, and the child as possibly
# alive, for this many minutes after its last write when the transcript end
# marker is absent (Test-UagTranscriptOpen).
$script:UagTranscriptOpenMinutes = 10

function Invoke-UagBetweenPolls { if ($script:UagBetweenPolls) { & $script:UagBetweenPolls } }

