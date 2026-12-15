<#
.SYNOPSIS
    Create a package folder from a vendor's installer (.msi or .exe) — what Packwright's wizard
    does, on the command line.

.DESCRIPTION
    "I have an installer file" in Packwright, without its window, so that a script - or an AI
    agent working in this folder - gets the package folder a person would get from the wizard:

      - identifies the installer: MSI, Inno Setup, NSIS, WiX Burn or InstallShield, and fills in
        the silent install command that goes with it (Get-InstallerInfo, Packwright.Package.ps1)
      - takes the name, publisher and version from the MSI, or from the .exe's version information
      - for an MSI, writes the detection rule on its product code and the msiexec uninstall command
      - takes the app's icon out of the installer as icon.png: an .exe's own icon, the product
        icon an MSI shows in Apps and features - read, never run
      - creates <PackageRoot>\<Name> <Version>, copies the installer in and writes app.json there,
        with the settings the wizard gives every such package
      - says what the package still lacks, with the checks Publish-IntuneWinApp makes

    An .exe carries no product code, so its package has no detection rule yet. Install it on
    this computer with Test-IntuneWinApp.ps1 -WriteDetection, which writes the rule from the
    Apps and features entry the install adds - or open the folder in Packwright and use
    Find the app on this computer.

    Nothing is published. Build and publish the folder with Publish-IntuneWinApp.ps1, which
    Packwright opens like any other.

.PARAMETER Installer
    The .msi or .exe the vendor ships.

.PARAMETER PackageRoot
    Where the package folder is created. Default: the studio's package folder (Settings), else
    %USERPROFILE%\IntunePackages.

.PARAMETER FolderName
    The package folder's name. Default: '<Name> <Version>', without the version when the name
    already has it.

.PARAMETER Name
    The app's name in Intune and the Company Portal. Default: the installer's product name.

.PARAMETER Publisher
    Default: the installer's manufacturer or company name.

.PARAMETER Version
    Default: the installer's product version.

.PARAMETER Description
    Shown in the Company Portal. Optional.

.PARAMETER InstallCommand
    Default: the silent command for the installer type found. For an installer of a type that
    is not recognised, give the vendor's silent switches here.

.PARAMETER UninstallCommand
    Default: msiexec /x with the product code for an MSI; for an .exe, what the installer type
    says, which is often nothing until the app is installed (see -WriteDetection on
    Test-IntuneWinApp.ps1, which takes it from the app's registry entry).

.PARAMETER NoIcon
    Do not take the icon out of the installer.

.PARAMETER Force
    Write into a folder that already holds files. Files with the same names are overwritten.

.EXAMPLE
    .\New-InstallerPackage.ps1 -Installer "$HOME\Downloads\7z2606-x64.msi" -Name '7-Zip' -Version 26.06

    An MSI: name, publisher, commands and the detection rule come from the MSI. Ready to publish.

.EXAMPLE
    .\New-InstallerPackage.ps1 -Installer "$HOME\Downloads\npp.8.8.9.Installer.x64.exe"
    .\Test-IntuneWinApp.ps1 -SourceFolder "$HOME\IntunePackages\Notepad++ 8.8.9" -Elevate -WriteDetection

    An NSIS .exe: installed silently with /S. The test install writes the detection rule and
    the uninstall command from what the install added to Apps and features.

.OUTPUTS
    Folder, Manifest (the path of app.json), SetupFile, Engine, Hint, Detection (whether app.json
    has a detection rule), Icon, Issues (what Publish-IntuneWinApp would stop at or warn about)
    and NextSteps (the commands that come next).

.NOTES
    Author    : Love A
    File Name : New-InstallerPackage.ps1, with Packwright.Package.ps1 next to it, and
                New-WinGetPackage.ps1 for the icon
    Requires  : PowerShell 7, Windows.

    Versioned with Build-IntuneWinApp.ps1 (Build): its changes are under Build in CHANGELOG.md.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Position = 0)]
    [string]$Installer,

    [string]$PackageRoot,

    [string]$FolderName,

    [string]$Name,

    [string]$Publisher,

    [string]$Version,

    [string]$Description,

    [string]$InstallCommand,

    [string]$UninstallCommand,

    [switch]$NoIcon,

    [switch]$Force
)

# Fails the same way whether the script is run or dot-sourced. See the note in
# Packwright.ps1 on why the BOM is what keeps this line reachable.
if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw ("New-InstallerPackage needs PowerShell 7 — this is Windows PowerShell $($PSVersionTable.PSVersion). " +
           'Start pwsh and run it from there (winget install Microsoft.PowerShell).')
}

# What an installer is and what its package holds is Packwright.Package.ps1's to say, for this
# script and the studio's wizard alike
if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Packwright.Package.ps1'))) {
    throw "New-InstallerPackage needs Packwright.Package.ps1 next to it, in $PSScriptRoot. Keep the Packwright scripts together."
}
. (Join-Path $PSScriptRoot 'Packwright.Package.ps1')
$script:InstallerIconEngine = Join-Path $PSScriptRoot 'New-WinGetPackage.ps1'

# The studio's package folder (Settings), as New-WinGetPackage.ps1 reads it
function Get-InstallerPackageRoot {
    $settings = Join-Path $env:APPDATA 'Packwright\settings.json'
    try {
        $saved = "$((Get-Content -LiteralPath $settings -Raw -ErrorAction Stop | ConvertFrom-Json).PackageRoot)".Trim()
        if ($saved) { return $saved }
    }
    catch { }
    Join-Path $env:USERPROFILE 'IntunePackages'
}

# The installer's icon as a PNG in Folder, read out of the file and never run: an .exe's own
# icon, or the product icon an MSI shows in Apps and features. Taken by New-WinGetPackage.ps1's
# functions, which do the same for an installer WinGet downloads - read in here, in a function of
# their own, because that script's parameters would otherwise overwrite this one's. @{ File; Size;
# Note }: File $null and the reason in Note when there is none.
function Save-InstallerIcon {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Folder)
    if (-not (Test-Path -LiteralPath $script:InstallerIconEngine)) {
        return [pscustomobject]@{ File = $null; Size = $null; Note = 'New-WinGetPackage.ps1, which reads icons, is not next to this script' }
    }
    try { . $script:InstallerIconEngine }
    catch { return [pscustomobject]@{ File = $null; Size = $null; Note = "New-WinGetPackage.ps1 could not be read: $($_.Exception.Message)" } }
    # No $source, $version, $force or $id in here: read in, that script's parameters are variables
    # of this function, and $Source refuses any value but msstore or winget
    $destination = Join-Path $Folder 'icon.png'
    $iconFile = if ([IO.Path]::GetExtension($Path) -ieq '.msi') { Export-MsiProductIcon -Path $Path -Folder $Folder } else { $Path }
    if (-not $iconFile) { return [pscustomobject]@{ File = $null; Size = $null; Note = 'the MSI holds no product icon' } }
    $size = Export-WinGetFileIcon -File $iconFile -Destination $destination
    if (-not $size) { return [pscustomobject]@{ File = $null; Size = $null; Note = 'the installer holds no icon' } }
    [pscustomobject]@{ File = $destination; Size = $size; Note = "the installer ($($size)x$($size))" }
}

function New-InstallerPackage {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$Installer,
        [string]$PackageRoot, [string]$FolderName,
        [string]$Name, [string]$Publisher, [string]$Version, [string]$Description,
        [string]$InstallCommand, [string]$UninstallCommand,
        [switch]$NoIcon, [switch]$Force
    )
    # A folder is either where the installer is - name the file - or a package already
    if (Test-Path -LiteralPath $Installer -PathType Container) {
        throw ("$Installer is a folder. Name the .msi or .exe in it. A folder that already holds a package - PSADT, an install script " +
               'with its files, or an app.json - needs no new one: build, test or publish that folder as it is (Publish-IntuneWinApp.ps1 -SourceFolder).')
    }
    if (-not (Test-Path -LiteralPath $Installer -PathType Leaf)) { throw "The installer was not found: $Installer" }
    $Installer = (Resolve-Path -LiteralPath $Installer).ProviderPath
    $extension = [IO.Path]::GetExtension($Installer)
    # As the wizard says it: a script installs the payload beside it, and that package is a folder
    if ($extension -in '.ps1', '.cmd', '.bat') {
        throw ('This makes a package around one vendor .exe or .msi. A package that installs with a script is a folder: ' +
               'put the script and its files in one, and build or publish that folder (Publish-IntuneWinApp.ps1 -SourceFolder).')
    }
    if ($extension -notin '.exe', '.msi') { throw "The installer must be an .exe or an .msi, not $([IO.Path]::GetFileName($Installer))." }

    $work = Join-Path ([IO.Path]::GetTempPath()) ('Packwright-installer-{0}' -f [guid]::NewGuid().ToString('N'))
    # Reading the installer changes nothing, so it is done under -WhatIf too
    $null = New-Item -ItemType Directory -Path $work -Force -WhatIf:$false
    try {
        # One on a share is read from a copy on this disk: Windows Installer may refuse to open an
        # MSI there, and the name, version and product code would then quietly be missing. The
        # copy is what goes into the package; the original is left where it is.
        if (-not (Test-LocalPath $Installer)) {
            Write-Host "Copying $([IO.Path]::GetFileName($Installer)) from $(Split-Path -Parent $Installer) to read it on this computer..."
            $localCopy = Join-Path $work ([IO.Path]::GetFileName($Installer))
            Copy-Item -LiteralPath $Installer -Destination $localCopy -WhatIf:$false
            $Installer = $localCopy
        }
        $inner = [hashtable]::new($PSBoundParameters)
        $inner.Installer = $Installer
        $inner.Work = $work
        New-InstallerPackageIn @inner
    }
    finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue -WhatIf:$false }
}

# The rest of New-InstallerPackage, with the installer where it can be read and a work folder for
# the icon, which the caller removes
function New-InstallerPackageIn {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$Work, [Parameter(Mandatory)][string]$Installer,
        [string]$PackageRoot, [string]$FolderName,
        [string]$Name, [string]$Publisher, [string]$Version, [string]$Description,
        [string]$InstallCommand, [string]$UninstallCommand,
        [switch]$NoIcon, [switch]$Force
    )
    $info = Get-InstallerInfo -Path $Installer
    $values = @{
        Name      = $(if ("$Name".Trim()) { $Name } else { $info.Name })
        Publisher = $(if ("$Publisher".Trim()) { $Publisher } else { $info.Publisher })
        Version   = $(if ("$Version".Trim()) { $Version } else { $info.Version })
        Install   = $(if ("$InstallCommand".Trim()) { $InstallCommand } else { $info.InstallCommand })
        Uninstall = $(if ($PSBoundParameters.ContainsKey('UninstallCommand')) { $UninstallCommand } else { $info.UninstallCommand })
    }
    if (-not "$($values.Name)".Trim()) { throw "$($info.FileName) does not say what the app is called. Give it with -Name." }
    if (-not "$($values.Publisher)".Trim()) { throw "$($info.FileName) does not say who publishes it. Give it with -Publisher." }
    # An MSI's rule goes by its product code; an .exe has nothing to go by until it is installed
    $detection = if ($info.ProductCode) { [ordered]@{ type = 'msi'; productCode = $info.ProductCode } } else { $null }
    $manifest = New-InstallerManifest -Name $values.Name -Publisher $values.Publisher -Version $values.Version -Description $Description `
                    -InstallCommand $values.Install -UninstallCommand $values.Uninstall -Detection $detection

    if (-not $PackageRoot) { $PackageRoot = Get-InstallerPackageRoot }
    if (-not $FolderName) { $FolderName = Get-InstallerFolderName -Name $values.Name -Version $values.Version }
    $FolderName = ($FolderName -replace '[\\/:*?"<>|]', '').Trim()
    if (-not $FolderName) { throw 'The package folder needs a name. Give it with -FolderName.' }
    $target = Join-Path $PackageRoot $FolderName
    if ((Test-Path -LiteralPath $target) -and @(Get-ChildItem -LiteralPath $target -Force).Count -and -not $Force) {
        throw "The folder already exists and is not empty: $target. Pass -Force to write into it anyway; files with the same names are overwritten."
    }
    if (-not $PSCmdlet.ShouldProcess($target, "Create a package folder for $($info.FileName)")) { return }

    # A logo is optional: nothing about one stops the package from being made
    $icon = if ($NoIcon) { [pscustomobject]@{ File = $null; Size = $null; Note = 'not asked for (-NoIcon)' } }
            else {
                try { Save-InstallerIcon -Path $Installer -Folder $Work }
                catch { [pscustomobject]@{ File = $null; Size = $null; Note = "it could not be read: $($_.Exception.Message)" } }
            }
    $folder = Save-InstallerPackage -InstallerPath $Installer -TargetFolder $target -Manifest $manifest -IconSource $icon.File

    # What Publish-IntuneWinApp would stop at, or warn about, in the folder as it now is
    $issues = @(Get-PackageCheck -Folder $folder -InstallCommand $manifest.installCommandLine -UninstallCommand $manifest.uninstallCommandLine `
                    -Version "$($manifest.version)" -Detection $manifest.detection -SetupFile $info.FileName -SetupVersion "$($info.Version)" `
                    -PackageProductCode "$($info.ProductCode)")
    $quoted = "`"$folder`""
    $next = [Collections.Generic.List[string]]::new()
    if (-not $manifest.detection) { $next.Add(".\Test-IntuneWinApp.ps1 -SourceFolder $quoted -Elevate -WriteDetection") }
    $next.Add(".\Publish-IntuneWinApp.ps1 -SourceFolder $quoted -WhatIf")
    $next.Add(".\Publish-IntuneWinApp.ps1 -SourceFolder $quoted")

    [pscustomobject]@{
        Folder    = $folder
        Manifest  = Join-Path $folder 'app.json'
        SetupFile = $info.FileName
        Engine    = $info.Engine
        Hint      = $info.Hint
        Detection = [bool]$manifest.detection
        Icon      = $icon
        Issues    = $issues
        NextSteps = @($next)
        App       = $manifest
    }
}

# What was made, as the wizard's last step shows it, and what comes next
function Write-InstallerPackageSummary {
    param([Parameter(Mandatory)]$Created)
    $app = $Created.App
    $detection = if (-not $app.detection) { 'NOT SET - Intune cannot tell whether the app is installed until it is' }
                 elseif ($app.detection.type -eq 'msi') { "MSI product code $($app.detection.productCode)" }
                 else { "$($app.detection.type) rule" }
    Write-Host "Package folder: $($Created.Folder)" -ForegroundColor Cyan
    Write-Host "  setup file:  $($Created.SetupFile) ($($Created.Engine))"
    Write-Host "  app name:    $($app.displayName)"
    Write-Host "  publisher:   $($app.publisher)"
    Write-Host "  version:     $(if ($app.version) { $app.version } else { '(none)' })"
    Write-Host "  install:     $($app.installCommandLine)"
    Write-Host "  uninstall:   $(if ($app.uninstallCommandLine) { $app.uninstallCommandLine } else { '(empty - Intune needs one before it publishes)' })"
    Write-Host "  detection:   $detection"
    Write-Host "  logo:        $(if ($Created.Icon.File) { "icon.png, from $($Created.Icon.Note)" } else { "none - $($Created.Icon.Note)" })"
    Write-Host "  $($Created.Hint)"
    foreach ($issue in @($Created.Issues | Where-Object { $_.Field -ne 'detection' -or $app.detection })) {
        $color = if ($issue.Severity -eq 'Block') { 'Red' } else { 'Yellow' }
        Write-Host "  $(if ($issue.Severity -eq 'Block') { 'Must be fixed before publishing' } else { 'Check' }): $($issue.Message)" -ForegroundColor $color
    }
    if ($Created.Engine -eq 'unknown') {
        Write-Host "  The installer type was not recognised: the install command runs it without switches. Look up the vendor's silent switches and give them with -InstallCommand." -ForegroundColor Yellow
    }
    Write-Host 'Next:'
    foreach ($step in $Created.NextSteps) { Write-Host "  $step" }
}

# Run directly with -Installer; dot-source the file to only load the functions.
if ($MyInvocation.InvocationName -ne '.' -and $PSBoundParameters.ContainsKey('Installer')) {
    $created = New-InstallerPackage @PSBoundParameters
    if ($created) {
        Write-InstallerPackageSummary -Created $created
        $created
    }
}
