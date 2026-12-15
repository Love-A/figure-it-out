<#
.SYNOPSIS
    Install (or uninstall) a package on this computer the way Intune would, and check the result
    with the package's own requirement and detection rules.

.DESCRIPTION
    The step between "it builds" and "it works on the devices". Reads app.json in a package
    folder and does what the Intune Management Extension does with it:

      - copies the package to a folder of its own, as Intune extracts it, and runs the command
        from there - a folder only SYSTEM and administrators can change, as Intune's IMECache
      - fills in what app.json leaves out the way Publish-IntuneWinApp does, with the same
        functions (Packwright.Package.ps1): the commands of a PSADT, MSI or script package and
        an MSI's product code, so a package that publishes without them tests without them
      - runs it as SYSTEM through a one-off scheduled task, or as the signed-in user for an app
        that installs per user — never as the administrator who started the test
      - starts it from a 32-bit cmd.exe, as Intune does: 'powershell.exe' in a command then means
        the 32-bit PowerShell, exactly as on a device
      - evaluates the requirement rules first and the detection rule before and after, in the
        same account the app runs as — an app already detected is not installed again, just as
        Intune would not
      - lists the Apps and features entries the install added, which is what a detection rule is
        best written from - and with -WriteDetection writes the rule from it into app.json, as
        the studio offers to

    Changes this computer: the app is really installed. Run it again with -Action Uninstall to
    remove it. Needs to run elevated — or, with -Elevate, asks Windows for that itself.

.PARAMETER SourceFolder
    The package folder (the one holding app.json - which an MSI or PSADT package may go without).

.PARAMETER Action
    Install (default) or Uninstall.

.PARAMETER Force
    Run the install even when the detection rule already finds the app.

.PARAMETER ResultPath
    Also write the result as JSON to this file (Packwright reads it from there).

.PARAMETER TimeoutMinutes
    How long the command may run: by default what app.json gives as maxRunTimeInMinutes, else
    Intune's default of 60 minutes.

.PARAMETER Pause
    Wait for Enter before the window closes, so the result can be read.

.PARAMETER Elevate
    From a PowerShell that is not elevated: ask Windows for administrator rights (UAC — an
    administrator's sign-in where this account is not one), run the test in a window of its
    own and show its result here. Saying no is not an error: nothing is run, and the result
    says 'Not tested'. Building and publishing never need the test.

.PARAMETER WriteDetection
    After an install that succeeded and that the detection rule did not find - an .exe package
    with no rule yet, typically - write the rule into app.json from the one entry the install
    added to Apps and features: its uninstall key, and DisplayVersion at least the version it
    has. An uninstall command app.json lacks is taken from the entry's QuietUninstallString, or
    its msiexec product code. Nothing is written when the install added several entries (they
    are listed, and the choice is yours) or none, or when the rule already found the app.

.EXAMPLE
    .\Test-IntuneWinApp.ps1 -SourceFolder "C:\IntunePackages\7-Zip 26.04"

.EXAMPLE
    .\Test-IntuneWinApp.ps1 -SourceFolder "C:\IntunePackages\Notepad++ 8.8.9" -Elevate -WriteDetection

    An .exe package made by New-InstallerPackage.ps1, which has no detection rule yet: installed
    here, and the rule written from the Apps and features entry the install added.

.EXAMPLE
    .\Test-IntuneWinApp.ps1 -SourceFolder "C:\IntunePackages\7-Zip 26.04" -Elevate

    The same from a PowerShell that is not elevated: Windows asks for administrator rights first.

.NOTES
    Author    : Love A
    Requires  : PowerShell 7, administrator rights (or -Elevate), Packwright.Package.ps1 next to it.

    Version history
    2026-12-14 - 1.7 - -WriteDetection writes the detection rule from the entry the install added
    2026-11-10 - 1.6 - A detection or requirement script kept outside the package folder is found
    2026-11-09 - 1.5 - Get-Help shows this help, not only the syntax
    2026-11-03 - 1.4 - Judged by the package's own return codes, and given its run time
    2026-11-03 - 1.3 - What app.json leaves out filled in by the same functions as Publish and the studio
    2026-11-02 - 1.2 - -Elevate asks Windows for administrator rights
    2026-10-28 - 1.1 - A folder only administrators can change, and app.json read as Publish reads it
    2026-10-08 - 1.0 - Initial version

    What each version changed: CHANGELOG.md
#>
[CmdletBinding()]
param(
    [string]$SourceFolder,

    [ValidateSet('Install', 'Uninstall')]
    [string]$Action = 'Install',

    [switch]$Force,

    [string]$ResultPath,

    [ValidateRange(1, 1440)]
    [int]$TimeoutMinutes = 60,

    [switch]$Pause,

    [switch]$Elevate,

    [switch]$WriteDetection
)

if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw ("Test-IntuneWinApp needs PowerShell 7 — this is Windows PowerShell $($PSVersionTable.PSVersion). " +
           'Start pwsh and run it from there (winget install Microsoft.PowerShell).')
}

# What -Elevate starts again in a window of its own
$script:TestScriptPath = $PSCommandPath

# What app.json leaves out is filled in by Packwright.Package.ps1, as for Publish and the studio
if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Packwright.Package.ps1'))) {
    throw "Test-IntuneWinApp needs Packwright.Package.ps1 next to it, in $PSScriptRoot. Keep the Packwright scripts together."
}
. (Join-Path $PSScriptRoot 'Packwright.Package.ps1')

# What runs inside the scheduled task, as SYSTEM or as the signed-in user, under Windows
# PowerShell 5.1 — so 5.1 syntax and plain ASCII. It reads its instructions from the work folder
# rather than its command line, so a command with quotes in it arrives exactly as app.json has it
# - and reads them as UTF-8, which 5.1 would otherwise take for the ANSI code page: a script or
# a command with an å in its name would not be found.
$script:TestRunner = @'
param([Parameter(Mandatory = $true)][string]$Work)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$plan = Get-Content -LiteralPath (Join-Path $Work 'plan.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$package = Join-Path $Work 'package'
$result = [ordered]@{
    Account = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    Requirements = @(); DetectedBefore = $null; Ran = $false; ExitCode = $null; Seconds = 0
    DetectedAfter = $null; DetectionDetail = ''; Error = ''
}

function Invoke-Script {
    # A detection or requirement script the way Intune runs it: Windows PowerShell, 64-bit unless
    # the rule says runAs32Bit, and what counts is the exit code, what it wrote, and whether it
    # wrote any error
    param([string]$Path, [bool]$Wow)
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $system = if ($Wow -and [Environment]::Is64BitOperatingSystem) { 'SysWOW64' } else { 'System32' }
    $start.FileName = Join-Path $env:SystemRoot "$system\WindowsPowerShell\v1.0\powershell.exe"
    $start.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $Path + '"'
    $start.UseShellExecute = $false; $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
    $start.WorkingDirectory = $package
    $process = [Diagnostics.Process]::Start($start)
    $stdout = $process.StandardOutput.ReadToEndAsync(); $stderr = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit(300000)) { try { $process.Kill() } catch { }; return [pscustomobject]@{ ExitCode = -1; Output = ''; Error = 'timed out after 5 minutes' } }
    $process.WaitForExit()
    [pscustomobject]@{ ExitCode = $process.ExitCode; Output = $stdout.Result.Trim(); Error = $stderr.Result.Trim() }
}

function Get-RuleScript {
    # The script of a detection or requirement rule: where the plan says the test left it - in
    # the copy of the package, or beside it when app.json keeps the script outside the package
    # folder - and else in the package, by the name app.json gives
    param($Rule)
    if ("$($Rule.scriptPath)") { return "$($Rule.scriptPath)" }
    Join-Path $package "$($Rule.scriptFile)"
}

function Get-RegistryKey {
    param([string]$KeyPath, [bool]$Wow)
    $parts = $KeyPath -split '\\', 2
    $hive = switch -Regex ($parts[0]) {
        '^(HKEY_LOCAL_MACHINE|HKLM)$' { [Microsoft.Win32.RegistryHive]::LocalMachine }
        '^(HKEY_CURRENT_USER|HKCU)$'  { [Microsoft.Win32.RegistryHive]::CurrentUser }
        default { $null }
    }
    if ($null -eq $hive -or $parts.Count -lt 2) { return $null }
    $view = if ($Wow) { [Microsoft.Win32.RegistryView]::Registry32 } else { [Microsoft.Win32.RegistryView]::Registry64 }
    [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, $view).OpenSubKey($parts[1])
}

function Test-Comparison {
    param([string]$Have, [string]$Operator, [string]$Want, [string]$Kind)
    if ($Kind -eq 'version') {
        try { $left = [version]$Have; $right = [version]$Want } catch { return $false }
    }
    elseif ($Kind -eq 'integer') {
        try { $left = [int64]$Have; $right = [int64]$Want } catch { return $false }
    }
    elseif ($Kind -eq 'float') {
        try { $left = [double]$Have; $right = [double]$Want } catch { return $false }
    }
    elseif ($Kind -eq 'dateTime') {
        try { $left = [datetime]$Have; $right = [datetime]$Want } catch { return $false }
    }
    else { $left = "$Have"; $right = "$Want" }
    switch ($Operator) {
        'equal'              { return $left -eq $right }
        'notEqual'           { return $left -ne $right }
        'greaterThan'        { return $left -gt $right }
        'greaterThanOrEqual' { return $left -ge $right }
        'lessThan'           { return $left -lt $right }
        'lessThanOrEqual'    { return $left -le $right }
        default              { return $true }
    }
}

# The detection rule, evaluated the way Intune evaluates it. @{ Detected; Detail }
function Test-Detection {
    $rule = $plan.Detection
    if (-not $rule) { return [pscustomobject]@{ Detected = $false; Detail = 'The package has no detection rule.' } }
    try {
        switch ("$($rule.type)") {
            'script' {
                $ran = Invoke-Script -Path (Get-RuleScript $rule) -Wow ([bool]$rule.runAs32Bit)
                $detected = $ran.ExitCode -eq 0 -and [bool]$ran.Output -and -not $ran.Error
                $detail = 'Detection script: exit {0}, wrote "{1}"{2}' -f $ran.ExitCode, $ran.Output, $(if ($ran.Error) { ", ERROR STREAM: $($ran.Error)" } else { '' })
                return [pscustomobject]@{ Detected = $detected; Detail = $detail }
            }
            'msi' {
                if (-not "$($rule.productCode)".Trim()) {
                    return [pscustomobject]@{ Detected = $false; Detail = 'The MSI rule names no product code, and the package holds no single MSI to take it from.' }
                }
                $installer = New-Object -ComObject WindowsInstaller.Installer
                $state = $installer.ProductState("$($rule.productCode)")
                [void][Runtime.InteropServices.Marshal]::ReleaseComObject($installer)
                return [pscustomobject]@{ Detected = ($state -eq 5); Detail = ('MSI product {0}: state {1} (5 = installed)' -f $rule.productCode, $state) }
            }
            'registry' {
                $key = Get-RegistryKey -KeyPath "$($rule.keyPath)" -Wow ([bool]$rule.check32BitOn64System)
                $type = if ($rule.detectionType) { "$($rule.detectionType)" } else { 'exists' }
                if ($type -eq 'doesNotExist') {
                    $missing = (-not $key) -or ($rule.valueName -and $null -eq $key.GetValue("$($rule.valueName)"))
                    return [pscustomobject]@{ Detected = $missing; Detail = "Registry $($rule.keyPath): must not exist - $(if ($missing) { 'it does not' } else { 'it does' })" }
                }
                if (-not $key) { return [pscustomobject]@{ Detected = $false; Detail = "Registry key $($rule.keyPath) does not exist." } }
                if (-not $rule.valueName -or $type -eq 'exists') {
                    $present = (-not $rule.valueName) -or ($null -ne $key.GetValue("$($rule.valueName)"))
                    return [pscustomobject]@{ Detected = $present; Detail = "Registry $($rule.keyPath) $($rule.valueName): $(if ($present) { 'exists' } else { 'value missing' })" }
                }
                $value = $key.GetValue("$($rule.valueName)")
                $ok = ($null -ne $value) -and (Test-Comparison -Have "$value" -Operator "$($rule.operator)" -Want "$($rule.detectionValue)" -Kind $type)
                return [pscustomobject]@{ Detected = $ok; Detail = ('Registry {0} {1} = "{2}", rule: {3} {4} {5}' -f $rule.keyPath, $rule.valueName, $value, $type, $rule.operator, $rule.detectionValue) }
            }
            'file' {
                $folder = "$($rule.path)"
                if ($rule.check32BitOn64System) { $folder = $folder -replace '(?i)%ProgramFiles%', ${env:ProgramFiles(x86)} }
                $full = Join-Path ([Environment]::ExpandEnvironmentVariables($folder)) "$($rule.fileOrFolderName)"
                $type = if ($rule.detectionType) { "$($rule.detectionType)" } else { 'exists' }
                $exists = Test-Path -LiteralPath $full
                switch ($type) {
                    'exists'       { return [pscustomobject]@{ Detected = $exists; Detail = "$full $(if ($exists) { 'exists' } else { 'does not exist' })" } }
                    'doesNotExist' { return [pscustomobject]@{ Detected = -not $exists; Detail = "$full must not exist - $(if ($exists) { 'it does' } else { 'it does not' })" } }
                    'version' {
                        $have = if ($exists) { (Get-Item -LiteralPath $full).VersionInfo.FileVersion } else { '' }
                        $ok = $exists -and (Test-Comparison -Have ("$have" -replace '[^\d.].*$', '') -Operator "$($rule.operator)" -Want "$($rule.detectionValue)" -Kind 'version')
                        return [pscustomobject]@{ Detected = $ok; Detail = "$full file version $have, rule: $($rule.operator) $($rule.detectionValue)" }
                    }
                    default { return [pscustomobject]@{ Detected = $exists; Detail = "$full exists: $exists (the $type comparison is not evaluated by this test)" } }
                }
            }
            default { return [pscustomobject]@{ Detected = $false; Detail = "Unknown detection type '$($rule.type)'." } }
        }
    }
    catch { return [pscustomobject]@{ Detected = $false; Detail = 'Evaluating the rule failed: ' + $_.Exception.Message } }
}

try {
    foreach ($requirement in @($plan.Requirements)) {
        if (-not $requirement) { continue }
        $ran = Invoke-Script -Path (Get-RuleScript $requirement) -Wow ([bool]$requirement.runAs32Bit)
        # With the defaults Publish-IntuneWinApp gives what the rule leaves out
        $kind = if ("$($requirement.detectionType)".Trim()) { "$($requirement.detectionType)".Trim() } else { 'boolean' }
        $operator = if ("$($requirement.operator)".Trim()) { "$($requirement.operator)".Trim() } else { 'equal' }
        $want = if ("$($requirement.detectionValue)".Trim()) { "$($requirement.detectionValue)".Trim() } else { 'true' }
        $met = $ran.ExitCode -eq 0 -and -not $ran.Error -and (Test-Comparison -Have $ran.Output -Operator $operator -Want $want -Kind $kind)
        $name = if ("$($requirement.displayName)".Trim()) { "$($requirement.displayName)".Trim() } else { [IO.Path]::GetFileName("$($requirement.scriptFile)") }
        $result.Requirements += [pscustomobject]@{ Name = $name; Met = $met; Output = $ran.Output; Error = $ran.Error }
    }
    $before = Test-Detection
    $result.DetectedBefore = $before.Detected
    $unmet = @($result.Requirements | Where-Object { -not $_.Met })
    $skip = $false
    if ($plan.Action -eq 'Install' -and $unmet) { $skip = $true; $result.Error = 'Not applicable: ' + (($unmet | ForEach-Object { $_.Name }) -join ', ') }
    elseif ($plan.Action -eq 'Install' -and $before.Detected -and -not $plan.Force) { $skip = $true }
    elseif ($plan.Action -eq 'Uninstall' -and -not $before.Detected -and -not $plan.Force) { $skip = $true }
    if (-not $skip) {
        # As Intune starts it: from a 32-bit process, in the package folder. And waited for the
        # way Intune waits: for that process alone, not for whatever it leaves running - an
        # installer that starts its app or a tray icon at the end is done when it exits.
        $shell = if ([Environment]::Is64BitOperatingSystem) { Join-Path $env:SystemRoot 'SysWOW64\cmd.exe' } else { Join-Path $env:SystemRoot 'System32\cmd.exe' }
        $command = Get-Content -LiteralPath (Join-Path $Work 'command.txt') -Raw -Encoding UTF8
        $start = New-Object System.Diagnostics.ProcessStartInfo
        $start.FileName = $shell
        $start.Arguments = '/s /c "' + $command.Trim() + '"'
        $start.WorkingDirectory = $package
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $minutes = if ($plan.TimeoutMinutes) { [int]$plan.TimeoutMinutes } else { 60 }
        $started = Get-Date
        $process = [Diagnostics.Process]::Start($start)
        $result.Ran = $true
        if ($process.WaitForExit($minutes * 60000)) { $result.ExitCode = $process.ExitCode }
        else {
            try { $process.Kill() } catch { }
            $result.Error = "Timed out: the command was still running after $minutes minutes, and Intune would have given up on it."
        }
        $result.Seconds = [int]((Get-Date) - $started).TotalSeconds
    }
    $after = Test-Detection
    $result.DetectedAfter = $after.Detected
    $result.DetectionDetail = $after.Detail
}
catch { $result.Error = $_.Exception.Message }
($result | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath (Join-Path $Work 'result.json') -Encoding UTF8
'@

function Get-ArpSnapshot {
    param([string]$UserSid)
    $roots = @(
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'; Hive = 'HKEY_LOCAL_MACHINE'; Is32 = $false }
        @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'; Hive = 'HKEY_LOCAL_MACHINE'; Is32 = $true }
    )
    if ($UserSid) { $roots += @{ Path = "Registry::HKEY_USERS\$UserSid\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"; Hive = 'HKEY_CURRENT_USER'; Is32 = $false } }
    $snapshot = @{}
    foreach ($root in $roots) {
        foreach ($key in @(Get-ChildItem -LiteralPath $root.Path -ErrorAction SilentlyContinue)) {
            $values = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
            if (-not "$($values.DisplayName)".Trim()) { continue }
            $id = '{0}|{1}|{2}' -f $root.Hive, $root.Is32, $key.PSChildName
            $snapshot[$id] = [pscustomobject]@{
                KeyPath = "$($root.Hive)\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$($key.PSChildName)"
                Is32Bit = $root.Is32; DisplayName = "$($values.DisplayName)".Trim(); DisplayVersion = "$($values.DisplayVersion)".Trim()
                Publisher = "$($values.Publisher)".Trim(); QuietUninstall = "$($values.QuietUninstallString)".Trim()
                Uninstall = "$($values.UninstallString)".Trim()
            }
        }
    }
    $snapshot
}

# What an exit code means, in Intune's words or WinGet's
function Get-ExitCodeMeaning {
    param($Code, [object[]]$ReturnCode = @(Get-PackageReturnCode))
    if ($null -eq $Code) { return '' }
    $code = [int]$Code
    $type = @($ReturnCode | Where-Object { $_.returnCode -eq $code } | ForEach-Object { $_.type }) | Select-Object -First 1
    $meanings = @{ success = 'success'; softReboot = 'success, restart needed (soft reboot)'; hardReboot = 'success, restart started (hard reboot)'
                   retry = 'retry: Intune tries again in five minutes, three times'; failed = 'failed' }
    if ($type -and $meanings.ContainsKey($type)) { return $meanings[$type] }
    if ($code -eq 1) { return 'failed' }
    $hex = '0x{0:X8}' -f $code
    $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hex -like '0x8A15*' -and $winget) {
        $text = @(& $winget.Source error $hex 2>$null | Where-Object { "$_".Trim() })
        if ($text) { return "failed: $($text -join ' ')" }
    }
    "failed ($hex)"
}

# A folder the package is run from as SYSTEM: only SYSTEM and administrators may change it, as
# with Intune's own IMECache. ProgramData lets every user add files and folders to the folders in
# it, and one that somebody else made there is theirs to change - so the test makes the folder
# the administrators' own each time, with ProgramData's permissions less that one, and the test
# folders made in it inherit them. Everyone can still look in.
function Protect-TestFolder {
    param([Parameter(Mandatory)][string]$Path)
    $null = New-Item -ItemType Directory -Path $Path -Force
    $folder = Get-Item -LiteralPath $Path -Force
    if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "$Path is a link to another folder. The test runs packages as SYSTEM from it, so it does not use a link there: remove it and test again."
    }
    $security = [Security.AccessControl.DirectorySecurity]::new()
    $security.SetOwner([Security.Principal.SecurityIdentifier]'S-1-5-32-544')
    $security.SetAccessRuleProtection($true, $false)
    foreach ($rule in @(@('S-1-5-18', 'FullControl'), @('S-1-5-32-544', 'FullControl'), @('S-1-5-32-545', 'ReadAndExecute'))) {
        $security.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.SecurityIdentifier]$rule[0], $rule[1], 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
    }
    try { [IO.FileSystemAclExtensions]::SetAccessControl($folder, $security) }
    catch {
        # Made by someone who shut the administrators out: take it back first
        $null = & takeown.exe /F $Path /A 2>&1
        [IO.FileSystemAclExtensions]::SetAccessControl($folder, $security)
    }
}

# What app.json leaves out, filled in as Publish-IntuneWinApp and the studio fill it in — by the
# same functions, in Packwright.Package.ps1: the setup file chosen as Build chooses it, its
# commands (PSADT's, msiexec for an MSI, a script and the Uninstall script beside it) and the
# product code of the MSI the package holds. @{ Install; Uninstall; ProductCode; MsiSetup }
function Get-PackageDefault {
    param([Parameter(Mandatory)][string]$Folder, [string]$InstallCommand)
    $setup = (Select-SetupFile -Folder $Folder -InstallCommand $InstallCommand).SetupFile
    $productCode = Find-PackageProductCode -Folder $Folder -SetupFile $setup
    $commands = Get-SetupCommand -Setup $setup -Folder $Folder -ProductCode $productCode
    @{ Install = $commands.Install; Uninstall = $commands.Uninstall; ProductCode = "$productCode"; MsiSetup = (Get-SetupKind $setup) -eq 'msi' }
}

# Where the runner finds the script of a detection or requirement rule. app.json names it as
# Publish-IntuneWinApp reads it: beside app.json, by a path from there, or by its full path. It
# is uploaded to Intune as script content, so it need not be in the package at all, and the
# studio's Browse button takes one from anywhere. A script in the package folder is in the copy
# the test runs from; one kept anywhere else is not, and used to be looked for there all the
# same - the rule then never found the app, whatever was installed. So that one is put beside the
# copy, in the folder only SYSTEM and administrators can change, and the rule comes back with
# scriptPath saying where its script is. One that is not there stops the test, as it stops a
# publish. A rule that is no script rule comes back as it is.
function Resolve-TestRuleScript {
    param($Rule, [Parameter(Mandatory)][string]$SourceFolder, [Parameter(Mandatory)][string]$Work, [string]$Label = 'detection')
    if (-not $Rule -or "$($Rule.type)" -ne 'script') { return $Rule }
    $file = "$($Rule.scriptFile)".Trim()
    if (-not $file) { throw "The $Label rule in app.json names no script. Nothing was run." }
    $full = if ([IO.Path]::IsPathRooted($file)) { $file } else { Join-Path $SourceFolder $file }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
        throw "The $Label script $file was not found. A name without a path is looked for beside app.json. Nothing was run."
    }
    $full = (Resolve-Path -LiteralPath $full).ProviderPath
    $root = $SourceFolder.TrimEnd('\') + '\'
    $resolved = [ordered]@{}
    foreach ($property in $Rule.PSObject.Properties) { $resolved[$property.Name] = $property.Value }
    if ($full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) {
        $resolved.scriptPath = Join-Path (Join-Path $Work 'package') $full.Substring($root.Length)
    }
    else {
        $beside = Join-Path $Work 'rules'
        $null = New-Item -ItemType Directory -Path $beside -Force
        $resolved.scriptPath = Join-Path $beside ('{0}-{1}' -f @(Get-ChildItem -LiteralPath $beside -File).Count, [IO.Path]::GetFileName($full))
        Copy-Item -LiteralPath $full -Destination $resolved.scriptPath -Force
    }
    [pscustomobject]$resolved
}

# As Intune judges it: the exit code first - a failure is a failure whatever the detection finds
# afterwards - and only after a successful one, the detection rule. What counts as success, retry
# or failure are the return codes the package is published with (Get-PackageReturnCode).
function Get-TestVerdict {
    param([Parameter(Mandatory)]$Ran, [string]$Action = 'Install', [object[]]$ReturnCode = @(Get-PackageReturnCode))
    $type = if ($null -ne $Ran.ExitCode) { @($ReturnCode | Where-Object { $_.returnCode -eq [int]$Ran.ExitCode } | ForEach-Object { $_.type }) | Select-Object -First 1 }
    if ($Ran.Error -like 'Not applicable*') { 'Not applicable' }
    elseif (-not $Ran.Ran -and $Ran.Error) { 'Could not run' }
    elseif (-not $Ran.Ran) { if ($Action -eq 'Install') { 'Already installed' } else { 'Not installed' } }
    elseif ($null -eq $Ran.ExitCode) { "$Action timed out" }
    elseif ($type -eq 'retry') { "$Action to be tried again ($($Ran.ExitCode))" }
    elseif ($type -notin 'success', 'softReboot', 'hardReboot') { "$Action failed" }
    elseif ($Action -eq 'Install' -and $Ran.DetectedAfter) { 'Installed and detected' }
    elseif ($Action -eq 'Install') { 'Not detected after install' }
    elseif (-not $Ran.DetectedAfter) { 'Uninstalled' }
    else { 'Still detected after uninstall' }
}

# What a test found, the same whether it ran here or elevated in a window of its own
function Write-TestOutcome {
    param([Parameter(Mandatory)]$Outcome)
    $color = if ($Outcome.Succeeded) { 'Green' } elseif ($Outcome.Verdict -eq 'Not tested') { 'Yellow' } else { 'Red' }
    Write-Host ''
    Write-Host "  $($Outcome.Verdict)" -ForegroundColor $color
    foreach ($requirement in $Outcome.Requirements) { Write-Host ("  requirement '{0}': {1}" -f $requirement.Name, $(if ($requirement.Met) { 'met' } else { "NOT met ($($requirement.Output) $($requirement.Error))".Trim() })) }
    if ($Outcome.Ran) { Write-Host ("  exit code {0} - {1} ({2} s)" -f $Outcome.ExitCode, $Outcome.ExitMeaning, $Outcome.Seconds) }
    elseif ($Outcome.Error) { Write-Host "  $($Outcome.Error)" }
    else { Write-Host '  The detection rule already found the app, so nothing was run (as Intune would). Use -Force to run it anyway.' }
    if ($null -ne $Outcome.DetectionDetail) { Write-Host "  detection: $($Outcome.DetectionDetail)" }
    if ($Outcome.Dependencies) { Write-Host "  depends on: $($Outcome.Dependencies -join ', ') - Intune installs that first; this test did not" -ForegroundColor Yellow }
    foreach ($entry in $Outcome.ArpAdded) { Write-Host ("  Apps and features, {0}: {1} {2}  [{3}]" -f $entry.Change, $entry.DisplayName, $entry.DisplayVersion, $entry.KeyPath) }
    foreach ($entry in $Outcome.ArpRemoved) { Write-Host ("  Apps and features, removed: {0} {1}" -f $entry.DisplayName, $entry.DisplayVersion) }
    if ($Outcome.LogTail) { Write-Host '  --- WinGet runner log (last lines) ---'; $Outcome.LogTail | ForEach-Object { Write-Host "  $_" } }
}

# -WriteDetection: the detection rule written into app.json from the entry the install added -
# the one the studio offers (Get-TestDetectionOffer) - or why none was. Done where the test was
# started: after -Elevate, by the PowerShell that asked for it, so app.json stays the packager's
# own file and not the administrator's. Says what it did; returns nothing.
function Write-TestDetection {
    param([Parameter(Mandatory)]$Outcome, [Parameter(Mandatory)][string]$SourceFolder)
    $entry = Get-TestDetectionOffer -Outcome $Outcome
    $added = @($Outcome.ArpAdded | Where-Object { $_.Change -eq 'added' })
    $said = if ($entry) {
                try { @(Set-ManifestDetection -Folder $SourceFolder -Entry $entry) }
                catch { @("No detection rule written: $($_.Exception.Message)") }
            }
            elseif ($Outcome.Action -ne 'Install') { @('No detection rule written: -WriteDetection writes one after an install.') }
            elseif (-not $Outcome.Ran) { @('No detection rule written: nothing was installed, so there is nothing to write it from.') }
            elseif ($Outcome.DetectedAfter) { @('No detection rule written: the rule app.json has already found the app.') }
            elseif ($null -eq $Outcome.ExitCode -or [int]$Outcome.ExitCode -notin 0, 1707, 3010, 1641) {
                @('No detection rule written: the install did not succeed, so what it left is no app to detect.')
            }
            elseif (-not $added.Count) {
                @('No detection rule written: the install added nothing to Apps and features, so there is no entry to write it from. ' +
                  "A file rule on the program's .exe (its file version) is the way for an app like this.")
            }
            else {
                @("No detection rule written: the install added $($added.Count) entries to Apps and features, and which one is the app is yours to say:") +
                @($added | ForEach-Object { "    $($_.DisplayName) $($_.DisplayVersion)  [$($_.KeyPath)]$(if ($_.Is32Bit) { ' (32-bit)' })" }) +
                @('  Write the rule from one of them into app.json, or open the folder in Packwright and use Find the app on this computer.')
            }
    $written = [bool]$entry -and $said[0] -notlike 'No detection rule written*'
    foreach ($line in $said) { Write-Host "  $line" -ForegroundColor $(if ($written) { 'Cyan' } else { 'Yellow' }) }
}

# One argument of a command line, quoted the way Windows splits it again: the backslashes before
# the closing quote doubled, or "C:\Packages\" would end in an escaped quote and run on into the
# arguments after it.
function ConvertTo-ProcessArgument {
    param([Parameter(Mandatory)][string]$Value)
    '"' + ($Value -replace '(\\+)$', '$1$1') + '"'
}

# Windows' UAC prompt, in a function of its own so the self-test can answer it instead
function Start-ElevatedProcess {
    param([Parameter(Mandatory)][string]$FilePath, [Parameter(Mandatory)][string]$Arguments)
    $start = [Diagnostics.ProcessStartInfo]::new($FilePath, $Arguments)
    $start.UseShellExecute = $true
    $start.Verb = 'runas'
    [Diagnostics.Process]::Start($start)
}

# -Elevate, from a PowerShell that is not elevated: this script again, in a window of its own that
# Windows asks administrator rights for, and its result read back from the file it leaves - as the
# studio's Test button does. A no to Windows is an answer, not a failure: nothing was run, and
# the outcome says the package was not tested.
function Invoke-ElevatedTest {
    param([Parameter(Mandatory)][string]$SourceFolder, [string]$Action = 'Install', [switch]$Force,
          [int]$TimeoutMinutes, [string]$ResultPath)
    $SourceFolder = (Resolve-Path -LiteralPath $SourceFolder).ProviderPath
    $handOver = Join-Path ([IO.Path]::GetTempPath()) ('Packwright-test-{0}.json' -f [guid]::NewGuid())
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (ConvertTo-ProcessArgument $script:TestScriptPath),
                   '-SourceFolder', (ConvertTo-ProcessArgument $SourceFolder), '-Action', $Action,
                   '-ResultPath', (ConvertTo-ProcessArgument $handOver))
    # Only a time limit that was given: without one, the test takes app.json's maxRunTimeInMinutes
    if ($TimeoutMinutes -gt 0) { $arguments += '-TimeoutMinutes', $TimeoutMinutes }
    if ($Force) { $arguments += '-Force' }
    Write-Host "$Action $SourceFolder the way Intune would, in a window of its own. Windows asks for administrator rights first." -ForegroundColor Cyan
    try { $process = Start-ElevatedProcess -FilePath (Join-Path $PSHOME 'pwsh.exe') -Arguments ($arguments -join ' ') }
    catch {
        # 1223: the UAC prompt was answered no, or closed. Anything else is a real failure.
        $declined = $false
        for ($exception = $_.Exception; $exception; $exception = $exception.InnerException) {
            if ($exception -is [ComponentModel.Win32Exception] -and $exception.NativeErrorCode -eq 1223) { $declined = $true }
        }
        if (-not $declined) { throw }
        $outcome = [pscustomobject]@{
            Action = $Action; Verdict = 'Not tested'; Succeeded = $false; Ran = $false
            Error = 'Administrator rights were not given, so nothing was run or installed.'
        }
        if ($ResultPath) { ($outcome | ConvertTo-Json) | Set-Content -LiteralPath $ResultPath -Encoding UTF8 }
        Write-TestOutcome -Outcome $outcome
        return $outcome
    }
    if ($process) { $process.WaitForExit() }
    $outcome = $null
    try { $outcome = Get-Content -LiteralPath $handOver -Raw -ErrorAction Stop | ConvertFrom-Json } catch { }
    Remove-Item -LiteralPath $handOver -Force -ErrorAction SilentlyContinue
    if (-not $outcome) {
        $outcome = [pscustomobject]@{
            Action = $Action; Verdict = 'No result'; Succeeded = $false; Ran = $null
            Error = 'The test window closed before the test had a result. Closed during the install, it may have left the app partly installed.'
        }
    }
    if ($ResultPath) { ($outcome | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $ResultPath -Encoding UTF8 }
    Write-TestOutcome -Outcome $outcome
    $outcome
}

function Test-IntuneWinApp {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceFolder,
        [ValidateSet('Install', 'Uninstall')][string]$Action = 'Install',
        [switch]$Force,
        [string]$ResultPath,
        [int]$TimeoutMinutes = 60,
        [switch]$Elevate,
        [switch]$WriteDetection
    )
    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        if ($Elevate) {
            $elevated = @{ SourceFolder = $SourceFolder; Action = $Action; Force = $Force; ResultPath = $ResultPath }
            if ($PSBoundParameters.ContainsKey('TimeoutMinutes')) { $elevated.TimeoutMinutes = $TimeoutMinutes }
            $outcome = Invoke-ElevatedTest @elevated
            # Here, not in the elevated window: app.json stays the packager's own file
            if ($WriteDetection) { Write-TestDetection -Outcome $outcome -SourceFolder (Resolve-Path -LiteralPath $SourceFolder).ProviderPath }
            return $outcome
        }
        throw ('The test runs the package as SYSTEM through a scheduled task, which needs an elevated PowerShell. Start it as administrator, ' +
               'or add -Elevate to have Windows ask for administrator rights.')
    }
    $SourceFolder = (Resolve-Path -LiteralPath $SourceFolder).ProviderPath
    $manifestPath = Join-Path $SourceFolder 'app.json'
    $hasManifest = Test-Path -LiteralPath $manifestPath
    $manifest = if ($hasManifest) { Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json } else { [pscustomobject]@{} }
    if ("$($manifest.winget.delivery)" -eq 'store') {
        throw 'An Intune Store app is installed by Intune itself; there is no command here to test. Publish it and assign it to a test device.'
    }
    # Judged as Intune will judge it: by the return codes it is published with, and given the time
    # it is given there — app.json's maxRunTimeInMinutes, unless -TimeoutMinutes says otherwise
    $returnCodes = @(Get-PackageReturnCode -Manifest $manifest)
    if (-not $PSBoundParameters.ContainsKey('TimeoutMinutes') -and "$($manifest.maxRunTimeInMinutes)" -match '^\d+$') {
        $TimeoutMinutes = [int]"$($manifest.maxRunTimeInMinutes)"
    }
    $defaults = Get-PackageDefault -Folder $SourceFolder -InstallCommand "$($manifest.installCommandLine)"
    $command = if ($Action -eq 'Install') { "$($manifest.installCommandLine)".Trim() } else { "$($manifest.uninstallCommandLine)".Trim() }
    $derived = -not $command
    if ($derived) { $command = if ($Action -eq 'Install') { $defaults.Install } else { $defaults.Uninstall } }
    if (-not $command -and -not $hasManifest) { throw "No app.json in $SourceFolder — save the package in Packwright first. Only a PSADT or MSI package does without one." }
    if (-not $command) { throw "app.json has no $($Action.ToLowerInvariant()) command." }

    # The detection rule as Publish-IntuneWinApp writes it: an MSI rule that names no product code,
    # or an MSI package with no rule at all, goes by the product code of the package's MSI
    $detection = $manifest.detection
    if (($detection -and "$($detection.type)" -eq 'msi' -and -not "$($detection.productCode)".Trim()) -or (-not $detection -and $defaults.MsiSetup)) {
        $detection = [pscustomobject]@{ type = 'msi'; productCode = $defaults.ProductCode }
    }
    $runAs = if ("$($manifest.runAsAccount)" -eq 'user') { 'user' } else { 'system' }

    # The account the app installs as. Per user means the person signed in at the console, as
    # Intune would — not the administrator who elevated this window, who may be someone else.
    $userName = $null; $userSid = $null
    if ($runAs -eq 'user') {
        $userName = (Get-CimInstance -ClassName Win32_ComputerSystem).UserName
        if (-not $userName) { throw 'This app installs per user, and nobody is signed in at the console to install it for.' }
        $userSid = ([Security.Principal.NTAccount]$userName).Translate([Security.Principal.SecurityIdentifier]).Value
    }

    $stamp = '{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), ([guid]::NewGuid().ToString('N').Substring(0, 6))
    $testRoot = Join-Path $env:ProgramData 'Packwright\Test'
    Protect-TestFolder -Path (Split-Path -Parent $testRoot)
    Protect-TestFolder -Path $testRoot
    $work = Join-Path $testRoot $stamp
    $package = Join-Path $work 'package'
    $null = New-Item -ItemType Directory -Path $package -Force
    # The scripts the rules name, where the runner will find them (Resolve-TestRuleScript). Before
    # the package is copied: a script that is not there stops the test with nothing copied or run.
    try {
        $detection = Resolve-TestRuleScript -Rule $detection -SourceFolder $SourceFolder -Work $work -Label 'detection'
        $requirements = @(foreach ($requirement in @($manifest.requirements)) {
            if ($requirement) { Resolve-TestRuleScript -Rule $requirement -SourceFolder $SourceFolder -Work $work -Label 'requirement' }
        })
    }
    catch {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    # By literal path: a folder named 'App [x64]' is a wildcard pattern to -Path, and matches nothing
    Get-ChildItem -LiteralPath $SourceFolder -Force | Copy-Item -Destination $package -Recurse -Force
    if ($userName) {
        # The signed-in user has to be able to write the result where the task leaves it
        & icacls.exe $work /grant "*${userSid}:(OI)(CI)M" /T /Q | Out-Null
    }
    $plan = [ordered]@{
        Action = $Action; Force = [bool]$Force; TimeoutMinutes = $TimeoutMinutes
        Detection = $detection; Requirements = $requirements
    }
    # With a byte order mark, so the runner under Windows PowerShell 5.1 reads them as UTF-8
    $withBom = [Text.UTF8Encoding]::new($true)
    [IO.File]::WriteAllText((Join-Path $work 'plan.json'), ($plan | ConvertTo-Json -Depth 8), $withBom)
    [IO.File]::WriteAllText((Join-Path $work 'command.txt'), $command, $withBom)
    [IO.File]::WriteAllText((Join-Path $work 'run.ps1'), $script:TestRunner, $withBom)

    Write-Host ("{0} '{1}' as {2}" -f $Action, $manifest.displayName, $(if ($userName) { $userName } else { 'SYSTEM' })) -ForegroundColor Cyan
    Write-Host "  command: $command$(if ($derived) { '  (not in app.json: as Publish-IntuneWinApp derives it)' })"
    Write-Host "  copy of the package: $package"
    $before = Get-ArpSnapshot -UserSid $userSid

    $taskName = "Packwright test $stamp"
    # The task scheduler is reached through CIM. When it cannot be, nothing has run: the copy of
    # the package is removed rather than left in ProgramData, where only an administrator can
    # remove it. It has been seen to fail with 'Cannot connect to CIM server. The specified
    # process is not part of a job.' when -Elevate was used from a terminal inside another app -
    # an AI agent's - while the same test passed in PowerShell started as administrator from the
    # Start menu.
    try {
        $shell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $taskAction = New-ScheduledTaskAction -Execute $shell -Argument ('-NoProfile -ExecutionPolicy Bypass -File "{0}" -Work "{1}"' -f (Join-Path $work 'run.ps1'), $work)
        $taskPrincipal = if ($userName) { New-ScheduledTaskPrincipal -UserId $userName -LogonType Interactive -RunLevel Limited }
                         else { New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest }
        $taskSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::FromMinutes($TimeoutMinutes + 10))
        $null = Register-ScheduledTask -TaskName $taskName -Action $taskAction -Principal $taskPrincipal -Settings $taskSettings -Force
    }
    catch {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        $reason = $_.Exception.Message
        throw ("The scheduled task the test runs in could not be created: $reason Nothing was installed." +
               $(if ($reason -like '*CIM*') { ' Start PowerShell 7 as administrator from the Start menu and run the test there, without -Elevate.' } else { '' }))
    }
    $resultFile = Join-Path $work 'result.json'
    try {
        Start-ScheduledTask -TaskName $taskName
        $deadline = (Get-Date).AddMinutes($TimeoutMinutes + 10)
        while (-not (Test-Path -LiteralPath $resultFile) -and (Get-Date) -lt $deadline) {
            Start-Sleep -Seconds 2
            $state = (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue).State
            if ($state -eq 'Ready' -and -not (Test-Path -LiteralPath $resultFile)) {
                Start-Sleep -Seconds 2
                if (-not (Test-Path -LiteralPath $resultFile)) { break }
            }
        }
    }
    finally { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue }
    if (-not (Test-Path -LiteralPath $resultFile)) {
        throw "The test task ended without a result. Its folder is kept for a look: $work"
    }
    $ran = Get-Content -LiteralPath $resultFile -Raw | ConvertFrom-Json

    $after = Get-ArpSnapshot -UserSid $userSid
    $added = @(foreach ($id in $after.Keys) {
        $entry = $after[$id]
        if (-not $before.ContainsKey($id)) { $entry | Add-Member -NotePropertyName Change -NotePropertyValue 'added' -PassThru }
        elseif ($before[$id].DisplayVersion -ne $entry.DisplayVersion) { $entry | Add-Member -NotePropertyName Change -NotePropertyValue "version $($before[$id].DisplayVersion) -> $($entry.DisplayVersion)" -PassThru }
    })
    $removed = @(foreach ($id in $before.Keys) { if (-not $after.ContainsKey($id)) { $before[$id] } })

    # The WinGet runner's own log, when this is a WinGet package or the WinGet runtime
    $logTail = @()
    $logName = if ($manifest.winget.id) { 'Packwright-WinGet-{0}.log' -f ("$($manifest.winget.id)" -replace '[^A-Za-z0-9._-]', '_') }
               elseif ($manifest.wingetRuntime) { 'Packwright-WinGet-runtime.log' }
    if ($logName) {
        $candidates = @((Join-Path $env:ProgramData "Microsoft\IntuneManagementExtension\Logs\$logName"))
        if ($userSid) {
            $profilePath = (Get-CimInstance -ClassName Win32_UserProfile | Where-Object { $_.SID -eq $userSid }).LocalPath
            if ($profilePath) { $candidates += Join-Path $profilePath "AppData\Local\Temp\$logName" }
        }
        $log = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if ($log) { $logTail = @(Get-Content -LiteralPath $log -Tail 40) }
    }

    # The apps this one depends on, which Intune installs first and this test does not
    $dependencies = @(foreach ($dependency in @($manifest.dependencies)) {
        if (-not $dependency) { continue }
        if ("$($dependency.displayName)".Trim()) { "$($dependency.displayName)".Trim() } else { "$($dependency.appId)".Trim() }
    })

    $verdict = Get-TestVerdict -Ran $ran -Action $Action -ReturnCode $returnCodes
    $outcome = [pscustomobject]@{
        Action          = $Action
        Verdict         = $verdict
        Succeeded       = $verdict -in 'Installed and detected', 'Uninstalled', 'Already installed', 'Not installed'
        Account         = $ran.Account
        Requirements    = @($ran.Requirements)
        DetectedBefore  = $ran.DetectedBefore
        Ran             = $ran.Ran
        ExitCode        = $ran.ExitCode
        ExitMeaning     = Get-ExitCodeMeaning $ran.ExitCode -ReturnCode $returnCodes
        Seconds         = $ran.Seconds
        DetectedAfter   = $ran.DetectedAfter
        DetectionDetail = $ran.DetectionDetail
        Error           = "$($ran.Error)"
        ArpAdded        = $added
        ArpRemoved      = $removed
        LogTail         = $logTail
        Dependencies    = $dependencies
        WorkFolder      = $work
    }
    if ($ResultPath) { ($outcome | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $ResultPath -Encoding UTF8 }
    Remove-Item -LiteralPath $package -Recurse -Force -ErrorAction SilentlyContinue

    Write-TestOutcome -Outcome $outcome
    if ($WriteDetection) { Write-TestDetection -Outcome $outcome -SourceFolder $SourceFolder }
    $outcome
}

# Run directly with -SourceFolder; dot-source the file to only load the function.
if ($PSBoundParameters.ContainsKey('SourceFolder')) {
    $exitCode = 0
    try {
        $testArgs = @{ SourceFolder = $SourceFolder; Action = $Action; Force = $Force; ResultPath = $ResultPath; Elevate = $Elevate
                       WriteDetection = $WriteDetection }
        # Only a time limit that was given: without one, app.json's maxRunTimeInMinutes decides
        if ($PSBoundParameters.ContainsKey('TimeoutMinutes')) { $testArgs.TimeoutMinutes = $TimeoutMinutes }
        $outcome = Test-IntuneWinApp @testArgs
        if (-not $outcome.Succeeded) { $exitCode = 1 }
    }
    catch {
        Write-Host "  $($_.Exception.Message)" -ForegroundColor Red
        if ($ResultPath) {
            ([pscustomobject]@{ Action = $Action; Verdict = 'Could not run'; Succeeded = $false; Error = $_.Exception.Message } | ConvertTo-Json) |
                Set-Content -LiteralPath $ResultPath -Encoding UTF8
        }
        $exitCode = 2
    }
    if ($Pause) { Write-Host ''; Read-Host 'Press Enter to close this window' | Out-Null }
    exit $exitCode
}
