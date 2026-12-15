<#
.SYNOPSIS
    Create or update a Win32 app in Intune from a .intunewin file (metadata + content upload).

.DESCRIPTION
    Publishes a .intunewin package to Intune as a Win32 app using Microsoft Graph
    (Microsoft.Graph.Authentication module only — no other dependencies):
      1. Reads package metadata (Detection.xml) straight out of the .intunewin file
      2. Stops at what can be shown to be wrong, as the studio's checklist does: a command that
         runs a file the package does not hold (with -SourceFolder), a detection rule that
         cannot match; and warns about what a copied package folder carries over unnoticed
      3. Decides whether this is a new app or an existing one (by display name, or -AppId)
      4. Creates the win32LobApp with display name, install/uninstall commands and detection rules
      5. Uploads the encrypted payload to Azure Storage in chunks (with SAS renewal for large files)
      6. Commits the content and points the app at the new content version
      7. Reads the app back and says which settings, if any, Intune holds otherwise than sent

    With -Update the run is idempotent — the same spec can be applied over and over: the app
    is created the first time and gets a new content version (plus refreshed metadata) after
    that. Assignments and an existing icon are never touched, and because the app is only
    switched over in the last step, a failed upload leaves it serving the previous version.
    Without -Update an existing app of the same name stops the run, so a re-publish cannot
    silently create a duplicate. An update lists the settings it changes before it changes
    them, and with -WhatIf that list is all it does.

    After a publish, app.json remembers the app it became, per tenant (an "intune" block), and
    the next run goes to that app even when it has been renamed in the portal since. A folder
    copied for the next release keeps finding the same app; one copied to start another app,
    and given another displayName, is stopped until -AppId says which app it is.

    Several package folders in one run are a batch. All of them are planned first - checked,
    built, matched with their apps, nothing changed in Intune - and then reviewed one at a
    time; the approved ones are published one after the other, unattended. What was approved
    is what is published: a package whose app.json or .intunewin changed since its review is
    left out. A batch file in Output\Batches keeps the decisions and the results, and -Batch
    publishes what it approved and is not published yet.

    App settings come from an app.json manifest (see app.example.json) placed next to the
    installation source (or given via -ManifestPath). Sensible defaults are derived when
    possible, so an MSI or PSADT package can often be published without any manifest at all:
      - PSADT packages  : Invoke-AppDeployToolkit.exe -DeploymentType Install/Uninstall -DeployMode Silent,
                          and name/publisher/version from AppVendor/AppName/AppVersion in the
                          $adtSession block of Invoke-AppDeployToolkit.ps1
      - MSI packages    : msiexec install/uninstall + product code detection rule
      - Script packages : the install script, and the Uninstall script beside it (with -SourceFolder)
      - Name/publisher/version fall back to MSI metadata when available
    Non-MSI packages always need a detection rule in the manifest (file/registry/script). These
    defaults are Packwright.Package.ps1's, which the studio and Test-IntuneWinApp use as well.

    Signs in app-only via an Entra app registration, configured in a gitignored '.secret' JSON
    file next to this script (see '.secret.template'). Fields: AppId, TenantId, GraphThumbprint
    (cert in the runner's cert store; preferred, esp. prod) and/or ClientSecret (dev
    convenience; wins over the cert if set). Explicit parameters override '.secret' fields. If
    neither '.secret' nor -ClientId is present, the script falls back to delegated interactive
    sign-in — see -SignIn for how that prompt is shown, which matters as soon as the caller has
    no console window.

    The app is created without assignments — assign it in the portal (or extend this script).

    Can be run directly:  .\Publish-IntuneWinApp.ps1 -Path ".\Output\7-zip\Invoke-AppDeployToolkit.intunewin"
    or dot-sourced and used in a pipeline:  Build-IntuneWinApp -SourceFolder X -PassThru | Publish-IntuneWinApp

.PARAMETER Path
    Path to the .intunewin file. Accepts pipeline input from Build-IntuneWinApp -PassThru.
    Left out for an Intune Store app (a WinGet package from the Microsoft Store whose app.json
    says delivery "store"): that is published from -ManifestPath alone, with nothing to upload.

.PARAMETER SourceFolder
    The package folder: where app.json is found, and what the checks before publishing look in.
    Populated automatically when piping from Build-IntuneWinApp. Given without -Path, the folder
    is built first with Build-IntuneWinApp.ps1 next to this script, so one command builds and
    publishes; with -MetadataOnly, nothing is built and the folder alone is enough.

    Several folders - or a wildcard that finds several - are a batch: planned together, reviewed
    one package at a time, and the approved ones published one after the other. A name without
    a folder is looked for in the studio's package folder (PackageRoot), then in the current one.
    -WhatIf shows the plan and every review; -Confirm:$false publishes without a review.

.PARAMETER Batch
    A batch file a batch review wrote (Output\Batches). Publishes what it approved and is not
    published yet - after a failure, or later - with the switches the batch was planned with,
    each package checked first against what was approved: the same files, the same app, the
    same settings changed. Asks nothing. Given alone.

.PARAMETER ManifestPath
    Optional explicit path to an app.json manifest. If omitted, app.json is searched for in
    SourceFolder and next to the .intunewin file.

.PARAMETER TenantId
    Tenant id/domain for Connect-MgGraph. Overrides the 'TenantId' field in '.secret'.

.PARAMETER ClientId
    App registration (client) id for app-only auth. Overrides the 'AppId' field in '.secret'.

.PARAMETER CertificateThumbprint
    Thumbprint of the app's certificate (CurrentUser\My or LocalMachine\My).
    Overrides the 'GraphThumbprint' field in '.secret'.

.PARAMETER ClientSecret
    Client secret for app-only auth (dev convenience; plaintext at rest — prefer the
    certificate in prod). Overrides the 'ClientSecret' field in '.secret'.

.PARAMETER SignIn
    How the delegated fallback prompts (ignored for app-only auth):
      Auto       - let the Graph SDK decide; on Windows that is the WAM broker, which
                   parents its prompt to the console window of the process (default)
      Browser    - turn WAM off and sign in in the default browser. Needed whenever the
                   process has no console window to parent a prompt to, or the prompt
                   would open behind a window — a GUI host, a background thread
      DeviceCode - print a code for https://microsoft.com/devicelogin. For remote
                   sessions and hosts with no browser. The SDK writes that code to the
                   console, so a host without one will not show it

.PARAMETER Update
    Make the run idempotent: create the app when Intune does not have it, and when it
    does, upload a new content version to that same app and re-assert its metadata from
    app.json. Assignments and the existing icon are left untouched. This is the switch
    to use from a pipeline, where the same spec is applied over and over.

.PARAMETER AppId
    Update this exact app instead of looking it up by display name. The stable key to
    use in automation, and the way to disambiguate when several apps share a name.
    Implies -Update.

.PARAMETER AllowDuplicateName
    Publish even when Intune already has a Win32 app with the same display name. Without
    it, publishing stops before anything is created — the usual cause is publishing the
    same package twice.

.PARAMETER MetadataOnly
    Change the settings of an app Intune already has — icon, description, detection and
    requirement rules, commands — from app.json, and upload nothing: the app keeps the
    content version it has. The .intunewin is not needed; -SourceFolder or -ManifestPath is
    enough, and what only the package could tell (the commands of an MSI without app.json,
    say) is left as Intune has it. Implies -Update, and never creates an app.

.EXAMPLE
    .\Publish-IntuneWinApp.ps1 -Path ".\Output\7-zip\Invoke-AppDeployToolkit.intunewin" -ManifestPath "C:\psadt\7-zip\app.json"

.EXAMPLE
    . .\Build-IntuneWinApp.ps1
    . .\Publish-IntuneWinApp.ps1
    Build-IntuneWinApp -SourceFolder "C:\psadt\7-zip" -PassThru | Publish-IntuneWinApp -WhatIf

    Builds and shows what would be created in Intune without doing it.

.EXAMPLE
    Build-IntuneWinApp -SourceFolder "C:\psadt\7-zip" -PassThru |
        Publish-IntuneWinApp -Update -Confirm:$false

    Applies the package as desired state: created the first time, a new content version
    on every later run. Safe to run from a scheduled task or a pipeline.

.EXAMPLE
    .\Publish-IntuneWinApp.ps1 -SourceFolder "C:\IntunePackages\7-Zip 26.04" -Update

    Builds the folder and publishes it in one command: the app it was published as before gets
    a new content version, and the first time it is created.

.EXAMPLE
    .\Publish-IntuneWinApp.ps1 -SourceFolder "C:\IntunePackages\7-Zip 26.04" -MetadataOnly -WhatIf

    Lists the settings Intune holds otherwise than app.json says, without changing them.
    Without -WhatIf it changes them, and the app keeps running the content it has.

.EXAMPLE
    .\Publish-IntuneWinApp.ps1 -Update -SourceFolder 'VLC*', 'Notepad++*', 'Visual Studio Code'

    A batch: the three packages in the studio's package folder are planned, reviewed one at a
    time and the approved ones published one after the other.

.EXAMPLE
    .\Publish-IntuneWinApp.ps1 -Batch '.\Output\Batches\Batch 2026-11-09 141203.json'

    Publishes what that review approved and is not published yet, as it was approved.

.NOTES
    Author    : Love A
    Requires  : Microsoft.Graph.Authentication (Connect-MgGraph/Invoke-MgGraphRequest)
    Permission: DeviceManagementApps.ReadWrite.All — Application permission (admin consent)
                for app-only auth, or delegated for the interactive fallback.

    Version history
    2026-11-09 - 1.15 - Get-Help shows this help, not only the syntax
    2026-11-09 - 1.14 - Several packages in one run, reviewed one at a time before any is published
    2026-11-03 - 1.13 - Return codes, a run time, uninstalling from the Company Portal and featuring in app.json, and its keys checked
    2026-11-03 - 1.12 - One command builds and publishes a folder, and app.json remembers the app it became
    2026-11-03 - 1.11 - Stops where the studio's checklist stops, and warns where it warns
    2026-11-02 - 1.10 - x64 without ARM64, -MetadataOnly, and changes listed before and checked after
    2026-10-12 - 1.9 - Says who it signed in as and explains a 403; roleScopeTagIds
    2026-10-08 - 1.8 - WinGet packages: requirement rules, dependencies, Store apps, source policy
    2026-09-24 - 1.7 - -Update works on an app Intune already has
    2026-09-08 - 1.6 - A duplicate-name check that cannot run stops the publish; uploads retried
    2026-09-04 - 1.5 - A failed sign-in stops the run; -SignIn
    2026-09-03 - 1.4 - Idempotent publishing: -Update, -AppId, -WhatIf
    2026-09-03 - 1.3 - Refuses a second app with the same display name unless -AllowDuplicateName
    2026-07-06 - 1.2 - Display name, publisher and version read from a PSADT package's $adtSession
    2026-07-06 - 1.1 - App-only sign-in through an Entra app registration (.secret)
    2026-07-06 - 1.0 - Initial version (create win32LobApp, chunked content upload, commit)

    What each version changed: CHANGELOG.md
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Position = 0)]
    [string]$Path,

    [Parameter(Position = 1)]
    [string]$ManifestPath,

    [string[]]$SourceFolder,

    [string]$Batch,

    [string]$TenantId,

    [string]$ClientId,

    [string]$CertificateThumbprint,

    [string]$ClientSecret,

    [switch]$Update,

    [string]$AppId,

    [switch]$AllowDuplicateName,

    [switch]$MetadataOnly,

    [ValidateSet('Auto', 'Browser', 'DeviceCode')]
    [string]$SignIn = 'Auto'
)

# Fails the same way whether the script is run or dot-sourced, and before anything reaches
# Intune. See the note in Packwright.ps1 on why the BOM is what keeps this line reachable.
if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw ("Publish-IntuneWinApp needs PowerShell 7 — this is Windows PowerShell $($PSVersionTable.PSVersion). " +
           'Start pwsh and run it from there (winget install Microsoft.PowerShell).')
}

# What app.json leaves out, and what can be shown to be wrong with a package, is
# Packwright.Package.ps1's to say, for this script, the studio, Build and Test alike
if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Packwright.Package.ps1'))) {
    throw "Publish-IntuneWinApp needs Packwright.Package.ps1 next to it, in $PSScriptRoot. Keep the Packwright scripts together."
}
. (Join-Path $PSScriptRoot 'Packwright.Package.ps1')

# What a batch review asks: one choice of several, with the host's own prompt. Out here rather
# than inside Publish-IntuneWinApp so that whatever hosts the review can stand in for it - the
# self-test answers from a list. Returns the index of the choice made.
function Read-PublishChoice {
    param([string]$Caption, [string]$Message, [string[]]$Choices, [int]$Default = -1)
    $options = [System.Collections.ObjectModel.Collection[System.Management.Automation.Host.ChoiceDescription]]::new()
    foreach ($choice in $Choices) { $options.Add([System.Management.Automation.Host.ChoiceDescription]::new($choice)) }
    $Host.UI.PromptForChoice($Caption, $Message, $options, $Default)
}

function Publish-IntuneWinApp {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        # Required for a Win32 app. An app.json that describes an Intune Store app (a WinGet
        # package from the Microsoft Store delivered as Intune's own Store app type) has no
        # content to upload and is published from -ManifestPath alone.
        [Parameter(Position = 0, ValueFromPipelineByPropertyName = $true)]
        [Alias('IntuneWinFile', 'FullName')]
        [string]$Path,

        # One package folder, or several: a batch, planned together, reviewed one package at a
        # time and published one at a time
        [Parameter(ValueFromPipelineByPropertyName = $true)]
        [string[]]$SourceFolder,

        [Parameter(Position = 1)]
        [string]$ManifestPath,

        # A batch file a review wrote: publishes what it approved and is not published yet
        [string]$Batch,

        [string]$TenantId,

        [string]$ClientId,

        [string]$CertificateThumbprint,

        [string]$ClientSecret,

        [switch]$Update,

        [string]$AppId,

        [switch]$AllowDuplicateName,

        [switch]$MetadataOnly,

        [ValidateSet('Auto', 'Browser', 'DeviceCode')]
        [string]$SignIn = 'Auto'
    )

    begin {
        $graphBase = 'https://graph.microsoft.com/beta'

        # Settings only: an app that is there, changed in place. Said before anyone signs in.
        if ($MetadataOnly) {
            if ($AllowDuplicateName) {
                throw '-MetadataOnly and -AllowDuplicateName contradict each other: one changes the app that is already there, the other creates a second one. Pick one.'
            }
            $Update = $true
        }

        # Several packages are published from their folders alone, each to its own app, and a
        # batch file with the switches it was planned with. Said before anyone signs in, and
        # again for a wildcard that turns out to find several folders.
        function Assert-BatchArgument {
            if ($Path -or $ManifestPath) {
                throw 'Several package folders are published from the folders alone: -Path and -ManifestPath name one package. Nothing was published.'
            }
            if ($AppId) {
                throw ('-AppId names one app, and several package folders were given. In a batch each package goes to the app its app.json ' +
                       'remembers or its name finds, and the review offers an app of a similar name. Nothing was published.')
            }
        }
        if ($Batch -and (@($SourceFolder | Where-Object { "$_".Trim() }).Count -or $Path -or $ManifestPath -or $AppId -or $MetadataOnly -or $AllowDuplicateName)) {
            throw ('-Batch publishes what a batch file approved, as it was planned - folders, -MetadataOnly and the rest included: give it alone. ' +
                   '-WhatIf shows what it would publish.')
        }
        if (@($SourceFolder | Where-Object { "$_".Trim() }).Count -gt 1) { Assert-BatchArgument }
        # A batch is reviewed package by package, unless -Confirm:$false says not to ask
        $batchNoReview = $PSBoundParameters.ContainsKey('Confirm') -and -not [bool]$PSBoundParameters['Confirm']

        # Auto-loading usually finds it; ask explicitly so a module that is present but not
        # auto-discovered still loads, and keep the reason when the load itself fails.
        $graphLoadError = $null
        if (-not (Get-Command Connect-MgGraph -ErrorAction SilentlyContinue)) {
            try   { Import-Module Microsoft.Graph.Authentication -ErrorAction Stop }
            catch { $graphLoadError = $_.Exception.Message }
        }
        if (-not (Get-Command Connect-MgGraph -ErrorAction SilentlyContinue)) {
            # "Install it" is no help to someone who just did. The usual causes are an install
            # that landed out of reach — Install-Module from Windows PowerShell 5.1 writes to
            # Documents\WindowsPowerShell, which PowerShell 7 does not read, and -Scope CurrentUser
            # while elevated installs into the administrator's profile — or a module sitting in a
            # redirected home directory that this process is not allowed to load from.
            $onDisk = @(Get-Module -ListAvailable Microsoft.Graph.Authentication -ErrorAction SilentlyContinue)
            $detail = if ($onDisk) {
                $found  = "$($onDisk[0].Path)"
                $remote = $found.StartsWith('\\') -or
                          $(try { [IO.DriveInfo]::new([IO.Path]::GetPathRoot($found)).DriveType -ne 'Fixed' } catch { $false })
                "It is at $found but could not be loaded." +
                    $(if ($remote) { ' That is a network location — install it on the local disk instead, from an ' +
                                     'elevated pwsh: Install-Module Microsoft.Graph.Authentication -Scope AllUsers.' } else { '' }) +
                    $(if ($graphLoadError) { " PowerShell said: $graphLoadError" } else { '' })
            }
            else {
                'Install it from PowerShell 7 (pwsh), as the same account that runs this tool, without elevating: ' +
                'Install-Module Microsoft.Graph.Authentication -Scope CurrentUser.' + [Environment]::NewLine +
                "Searched: $($env:PSModulePath)"
            }
            throw "Microsoft.Graph.Authentication is required. $detail"
        }

        # App credentials from a gitignored '.secret' JSON file next to this script
        # (see '.secret.template'). Explicit parameters override '.secret' fields.
        # The certificate lives in the runner's cert store, referenced by thumbprint.
        $secretFile = Join-Path -Path $PSScriptRoot -ChildPath '.secret'
        $cloudAuth  = $null
        if (Test-Path -LiteralPath $secretFile) {
            try { $cloudAuth = Get-Content -LiteralPath $secretFile -Raw -Encoding UTF8 | ConvertFrom-Json }
            catch { Write-Warning "Could not parse '$secretFile': $($_.Exception.Message)" }
        }
        function Get-SecretField {
            param([string]$Name)
            if ($cloudAuth -and ($cloudAuth.PSObject.Properties.Name -contains $Name)) { return $cloudAuth.$Name }
            return $null
        }
        $authTenantId   = if ($TenantId)              { $TenantId }              else { Get-SecretField 'TenantId' }
        $authClientId   = if ($ClientId)              { $ClientId }              else { Get-SecretField 'AppId' }
        $authThumbprint = if ($CertificateThumbprint) { $CertificateThumbprint } else { Get-SecretField 'GraphThumbprint' }
        $authSecret     = if ($ClientSecret)          { $ClientSecret }          else { Get-SecretField 'ClientSecret' }

        $ctx = Get-MgContext
        if (-not [string]::IsNullOrWhiteSpace($authClientId)) {
            # App-only auth via the Entra app registration
            if ([string]::IsNullOrWhiteSpace($authTenantId)) {
                throw "App-only auth requires a TenantId. Add it to '.secret' or pass -TenantId."
            }
            $reusable = $ctx -and $ctx.ClientId -eq $authClientId -and "$($ctx.AuthType)" -eq 'AppOnly'
            if (-not $reusable) {
                # Client secret wins over certificate if both are present (dev convenience);
                # the certificate is the preferred choice, especially in prod.
                if (-not [string]::IsNullOrWhiteSpace($authSecret)) {
                    $cred = [System.Management.Automation.PSCredential]::new(
                        $authClientId, (ConvertTo-SecureString $authSecret -AsPlainText -Force))
                    Connect-MgGraph -TenantId $authTenantId -ClientSecretCredential $cred -NoWelcome -ErrorAction Stop
                    Write-Host 'Connected to Microsoft Graph (app-only, client secret).' -ForegroundColor Cyan
                }
                elseif (-not [string]::IsNullOrWhiteSpace($authThumbprint)) {
                    Connect-MgGraph -TenantId $authTenantId -ClientId $authClientId `
                        -CertificateThumbprint $authThumbprint -NoWelcome -ErrorAction Stop
                    Write-Host 'Connected to Microsoft Graph (app-only, certificate).' -ForegroundColor Cyan
                }
                else {
                    throw "App-only auth requires GraphThumbprint or ClientSecret in '.secret' (or -CertificateThumbprint / -ClientSecret)."
                }
            }
        }
        elseif (-not $ctx -or ($ctx.Scopes -notcontains 'DeviceManagementApps.ReadWrite.All')) {
            # Fallback: delegated interactive sign-in (no '.secret' and no -ClientId).
            # By default the prompt is brokered by WAM, which parents itself to the console
            # window of the process. A host without one — a GUI, a hidden window — gives it
            # nothing to parent to and the prompt fails with an empty message, so those
            # callers pass -SignIn Browser and get the plain browser flow instead.
            # Microsoft Graph remembers the last interactive sign-in on this computer and uses it
            # again without a prompt, so "finish the prompt" would send people looking for one
            Write-Host ("No app credentials found ('.secret' missing) - signing in as you (-SignIn $SignIn). A sign-in prompt opens " +
                        'unless Microsoft Graph remembers your sign-in on this computer.') -ForegroundColor Yellow
            $connect = @{ Scopes = @('DeviceManagementApps.ReadWrite.All'); NoWelcome = $true; ErrorAction = 'Stop' }
            if ($authTenantId) { $connect.TenantId = $authTenantId }
            if ($SignIn -eq 'DeviceCode') { $connect.UseDeviceCode = $true }
            $graphOption = Get-Command Set-MgGraphOption -ErrorAction SilentlyContinue
            if ($SignIn -eq 'Browser' -and $graphOption) {
                # The switch was renamed: newer Microsoft.Graph.Authentication (2.41 has it) takes
                # -DisableLoginByWAM $true and no longer knows -EnableLoginByWAM. Calling the old
                # name there fails, WAM stays on, and the prompt dies for want of a window.
                if ($graphOption.Parameters.ContainsKey('DisableLoginByWAM')) { Set-MgGraphOption -DisableLoginByWAM $true }
                elseif ($graphOption.Parameters.ContainsKey('EnableLoginByWAM')) { Set-MgGraphOption -EnableLoginByWAM $false }
            }
            try { Connect-MgGraph @connect }
            catch {
                throw ("Interactive sign-in to Microsoft Graph failed: $($_.Exception.Message)" +
                       $(if ($SignIn -eq 'Auto') { ' Retry with -SignIn Browser if no sign-in window appeared.' } else { '' }))
            }
        }

        # Connect-MgGraph can report a failure without throwing. Stop here rather than let
        # every Graph call below fail on its own with 'Authentication needed' — half of them
        # non-terminating, which is how a run gets far enough to claim it created an app.
        $signedIn = Get-MgContext
        if (-not $signedIn) {
            throw ('Not connected to Microsoft Graph. Run "Connect-MgGraph -Scopes DeviceManagementApps.ReadWrite.All" ' +
                   'in this session, retry with -SignIn Browser, or set up app-only auth in ''.secret''.')
        }

        # The sign-in as Intune sees it, out of its own access token - decoded here and sent
        # nowhere: when it was made, the Entra roles in it, and the permissions Graph granted.
        # Intune goes by those roles (or by the ones it assigns itself, which a token does not
        # show), and they are the roles the account had when it signed in: one activated in
        # PIM since is not among them. @{ Issued; Roles; OtherRoles; Scopes }, or $null.
        $entraRoleNames = @{
            '62e90394-69f5-4237-9190-012177145e10' = 'Global Administrator'
            '3a2c62db-5318-420d-8d74-23affee5d9d5' = 'Intune Administrator'
            '7698a772-787b-4ac8-901f-60d6b08affd2' = 'Cloud Device Administrator'
            '9b895d92-2cd3-44c7-9d02-a6ac2d5ea5c3' = 'Application Administrator'
            '158c047a-c907-4556-b7ef-446551a6b5f7' = 'Cloud Application Administrator'
            'f2ef992c-3afb-46b9-b7cf-a126ee74c451' = 'Global Reader'
            'b79fbf4d-3ef9-4689-8143-76b194e85509' = ''   # every member's own: not a role anyone was given
        }
        function Get-SignInClaims {
            try {
                $response = Invoke-MgGraphRequest -Method GET -Uri "$graphBase/deviceAppManagement/mobileApps?`$top=1&`$select=id" `
                                -OutputType HttpResponseMessage -ErrorAction Stop
                $payload = "$($response.RequestMessage.Headers.Authorization.Parameter)".Split('.')[1]
                if (-not $payload) { return $null }
                $payload = $payload.Replace('-', '+').Replace('_', '/')
                $payload += '=' * ((4 - $payload.Length % 4) % 4)
                $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
                $ids = @($claims.wids | ForEach-Object { "$_".ToLowerInvariant() })
                [pscustomobject]@{
                    Issued     = [DateTimeOffset]::FromUnixTimeSeconds([int64]$claims.iat).LocalDateTime
                    Roles      = @($ids | ForEach-Object { $entraRoleNames[$_] } | Where-Object { $_ })
                    OtherRoles = @($ids | Where-Object { -not $entraRoleNames.ContainsKey($_) }).Count
                    Scopes     = @("$($claims.scp)" -split '\s+' | Where-Object { $_ })
                }
            }
            catch { $null }
        }
        function Format-SignInClaims {
            param($Claims)
            $roles = @($Claims.Roles) + @(if ($Claims.OtherRoles) { "$($Claims.OtherRoles) other Entra role(s)" })
            ('This sign-in was made {0:yyyy-MM-dd HH:mm} and carries {1}.' -f $Claims.Issued,
                $(if ($roles) { "the Entra role(s) $($roles -join ', ')" }
                  else { 'no Entra administrator role - Intune then goes by the roles it assigns itself (Tenant administration > Roles)' }))
        }

        # Whoever it is, said every time: a remembered sign-in gives no other sign of it, and a
        # publish to the wrong tenant is not found out until someone looks for the app
        Write-Host $(if ("$($signedIn.AuthType)" -eq 'AppOnly') { "Signed in to Microsoft Graph as the app $($signedIn.ClientId), tenant $($signedIn.TenantId)." }
                     elseif ($signedIn.Account) { "Signed in to Microsoft Graph as $($signedIn.Account), tenant $($signedIn.TenantId)." }
                     else { "Signed in to Microsoft Graph, tenant $($signedIn.TenantId)." }) -ForegroundColor Cyan
        $signInClaims = if ("$($signedIn.AuthType)" -ne 'AppOnly') { Get-SignInClaims }
        if ($signInClaims) { Write-Host (Format-SignInClaims $signInClaims) -ForegroundColor Cyan }

        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue

        # --- helpers -------------------------------------------------------------

        function Get-FirstValue {
            foreach ($v in $args) { if ($null -ne $v -and "$v" -ne '') { return $v } }
        }

        # A 403 from Intune, and what it usually means for whoever publishes. A delegated
        # sign-in carries the roles the account had when it signed in: an Intune role activated
        # in PIM after that is not in it, and Graph keeps using that sign-in until it expires,
        # which can be hours. An app registration needs the application permission instead.
        function Test-GraphForbidden {
            param($ErrorRecord)
            "$ErrorRecord" -match '\b403\b|Forbidden|not authorized to perform'
        }

        # What to do about it depends on what the sign-in carries, so the message says that first.
        # Disconnect-MgGraph alone is not enough: it leaves the tokens Graph keeps, in
        # %LOCALAPPDATA%\.IdentityService, and the next request takes one of those again.
        function Get-GraphForbiddenMessage {
            param([string]$Action)
            $forgetSignIn = 'Disconnect-MgGraph; Remove-Item ~\.mg\mg.authrecord.json, $env:LOCALAPPDATA\.IdentityService\mg.msal.cache.*'
            $context = Get-MgContext
            if ("$($context.AuthType)" -eq 'AppOnly') {
                return ("Intune refused to $Action (403 Forbidden): the app registration $($context.ClientId) needs the application permission " +
                        'DeviceManagementApps.ReadWrite.All, with admin consent. Nothing more was changed.')
            }
            $who = if ($context.Account) { $context.Account } else { 'the signed-in account' }
            $claims = Get-SignInClaims
            $message = "Intune refused to $Action (403 Forbidden) for $who. "
            if (-not $claims) {
                return ($message + 'If you activated an Intune role in PIM after signing in, the sign-in still carries the roles from before, and ' +
                        'Microsoft Graph keeps using it until it expires: sign in again - "Sign in again" in Packwright, or in PowerShell ' +
                        "$forgetSignIn - and publish again. Nothing more was changed.")
            }
            $message += (Format-SignInClaims $claims) + ' '
            if ($claims.Scopes -and $claims.Scopes -notcontains 'DeviceManagementApps.ReadWrite.All') {
                $message += ('It lacks the permission DeviceManagementApps.ReadWrite.All, which an administrator has to grant to Microsoft ' +
                             'Graph Command Line Tools in Entra ID (Enterprise applications). ')
            }
            elseif ($claims.Roles -contains 'Intune Administrator' -or $claims.Roles -contains 'Global Administrator') {
                $message += ('That role allows it, so Intune refuses for another reason: an access policy that needs a second administrator to ' +
                             'approve changes to apps (Multi Admin Approval, Tenant administration > Multi Admin Approval), or a role activated so ' +
                             'recently that Intune does not see it yet - wait a few minutes, sign in again and publish again. ')
            }
            else {
                $message += ('If you activate Intune Administrator in PIM, do it first, then sign in again - "Sign in again" in Packwright, or in ' +
                             "PowerShell $forgetSignIn - and publish again. If your rights come from a role assigned in Intune instead, it " +
                             'needs Mobile apps: Create, and when its assignment is limited to scope tags, the app has to carry one of them: add ' +
                             '"roleScopeTagIds": ["<tag id>"] to app.json. ')
            }
            $message + 'Nothing more was changed.'
        }

        # app.json's 'architecture' is in the words of applicableArchitectures, the property
        # this script used to write, where x64 took in ARM64 devices as well. Intune has since
        # replaced it with allowedArchitectures, where x64 means x64 alone, and no longer lets a
        # PATCH set the old one: "The ApplicableArchitectures property can only be set via
        # ODataAction: enableApplicableArchitectures". An update PATCHes the whole desired
        # state, so -Update failed on exactly that, at the last step and after the upload.
        # The value goes out as allowedArchitectures instead, translated the way Intune moved
        # its own apps across — arm64 wherever there was x64 — so an app.json keeps reaching
        # the devices it always did, and a created app and an updated one end up the same.
        # x64only is x64 in the new property's own sense, ARM64 left out: for a driver, or
        # anything else that has no ARM64 build and does not run under emulation.
        function ConvertTo-AllowedArchitecture {
            param([string]$Architecture)
            $expected = '(expected x64, x64only, x86, arm64, a comma list of them, or neutral for all three)'
            $tokens = @($Architecture -split '[,\s]+' | Where-Object { $_ })
            if ($tokens -contains 'x64' -and $tokens -contains 'x64only') {
                throw "Architecture '$Architecture' in manifest: x64 takes in ARM64 and x64only leaves it out. Pick one."
            }
            $wanted = @(foreach ($token in $tokens) {
                switch ($token) {
                    'x86'     { 'x86' }
                    'x64'     { 'x64', 'arm64' }
                    'x64only' { 'x64' }
                    'arm64'   { 'arm64' }
                    'neutral' { 'x86', 'x64', 'arm64' }
                    default   { throw "Architecture '$Architecture' in manifest: '$token' is not one Intune can target $expected." }
                }
            })
            if (-not $wanted) { throw "Architecture '$Architecture' in manifest names no architecture $expected." }
            # One fixed order, so the same app.json always sends the same value
            @('x86', 'x64', 'arm64' | Where-Object { $_ -in $wanted }) -join ','
        }

        # Reads ApplicationInfo (name, setup file, encryption info, MSI info) from the package
        function Get-IntuneWinMetadata {
            param([string]$FilePath)
            $zip = [System.IO.Compression.ZipFile]::OpenRead($FilePath)
            try {
                $entry = $zip.Entries | Where-Object { $_.FullName -eq 'IntuneWinPackage/Metadata/Detection.xml' }
                if (-not $entry) { throw "Not a valid .intunewin file (Detection.xml missing): $FilePath" }
                $reader = New-Object System.IO.StreamReader($entry.Open())
                try { $xml = [xml]$reader.ReadToEnd() } finally { $reader.Dispose() }
                return $xml.ApplicationInfo
            }
            finally { $zip.Dispose() }
        }

        # Extracts the encrypted payload (the file that actually gets uploaded)
        function Export-IntuneWinPayload {
            param([string]$FilePath, [string]$Destination)
            $zip = [System.IO.Compression.ZipFile]::OpenRead($FilePath)
            try {
                $entry = $zip.Entries | Where-Object { $_.FullName -eq 'IntuneWinPackage/Contents/IntunePackage.intunewin' }
                if (-not $entry) { throw "Payload IntunePackage.intunewin missing in: $FilePath" }
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $Destination, $true)
                return (Get-Item -LiteralPath $Destination)
            }
            finally { $zip.Dispose() }
        }

        function Wait-IntuneFileState {
            param([string]$Uri, [string]$State, [int]$TimeoutSec = 300)
            $deadline = (Get-Date).AddSeconds($TimeoutSec)
            do {
                $file = Invoke-MgGraphRequest -Method GET -Uri $Uri
                if ($file.uploadState -eq $State) { return $file }
                if ($file.uploadState -like '*failed*' -or $file.uploadState -like '*timedout*') {
                    throw "Intune returned uploadState '$($file.uploadState)' while waiting for '$State'."
                }
                Start-Sleep -Seconds 3
            } while ((Get-Date) -lt $deadline)
            throw "Timed out waiting for uploadState '$State' (last: $($file.uploadState))."
        }

        # One PUT of one block, retried on the failures that pass. A single transient 500 or
        # a dropped connection used to throw the whole upload away, and an 8 GB package is an
        # hour of it. Retrying a block is safe: the block id is unchanged, so a block that did
        # land is simply written again, and nothing is visible to Intune until the block list
        # is committed. A 403 is not retried — that is an expired SAS uri, which needs renewing
        # rather than repeating, and the renewal below handles it.
        function Send-BlobPut {
            param([string]$Uri, $Body, [hashtable]$Headers = @{}, [int]$Attempts = 4)
            for ($attempt = 1; ; $attempt++) {
                try { return Invoke-WebRequest -Method Put -Uri $Uri -Body $Body -Headers $Headers -UseBasicParsing }
                catch {
                    # No response at all (a dropped connection or a timeout) reads as 0
                    $status = [int]$_.Exception.Response.StatusCode
                    $worthRetrying = $attempt -lt $Attempts -and
                                     ($status -eq 0 -or $status -eq 408 -or $status -eq 429 -or $status -ge 500)
                    if (-not $worthRetrying) { throw }
                    $backoff = [int][Math]::Min(30, [Math]::Pow(2, $attempt))
                    Write-Warning ("Uploading a block failed (attempt $attempt of $Attempts" +
                                   $(if ($status) { ", HTTP $status" } else { ', no response' }) +
                                   "): $($_.Exception.Message) Retrying in $backoff s.")
                    Start-Sleep -Seconds $backoff
                }
            }
        }

        # Chunked block blob upload to the Azure Storage SAS uri Intune hands out
        function Send-IntuneAzureBlob {
            param([string]$FilePath, [string]$SasUri, [string]$FileUri)
            $chunkSize = 6MB
            $stream = [System.IO.File]::OpenRead($FilePath)
            try {
                $blockIds   = New-Object System.Collections.Generic.List[string]
                $buffer     = New-Object byte[] $chunkSize
                $index      = 0
                $totalRead  = 0L
                $renewTimer = [System.Diagnostics.Stopwatch]::StartNew()
                while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    $blockId = [Convert]::ToBase64String([System.Text.Encoding]::ASCII.GetBytes($index.ToString('D4')))
                    $blockIds.Add($blockId)
                    if ($read -lt $buffer.Length) {
                        $body = New-Object byte[] $read
                        [Array]::Copy($buffer, $body, $read)
                    } else {
                        $body = $buffer
                    }
                    $uri = '{0}&comp=block&blockid={1}' -f $SasUri, [Uri]::EscapeDataString($blockId)
                    Send-BlobPut -Uri $uri -Body $body -Headers @{ 'x-ms-blob-type' = 'BlockBlob' } | Out-Null
                    $index++
                    $totalRead += $read
                    Write-Progress -Activity 'Uploading content to Intune' -Status ('{0:N1} / {1:N1} MB' -f ($totalRead / 1MB), ($stream.Length / 1MB)) -PercentComplete ([int](100 * $totalRead / $stream.Length))

                    # SAS uris expire; renew if the upload runs long
                    if ($renewTimer.Elapsed.TotalMinutes -ge 7) {
                        Invoke-MgGraphRequest -Method POST -Uri "$FileUri/renewUpload" -Body '{}' -ContentType 'application/json' | Out-Null
                        $renewed = Wait-IntuneFileState -Uri $FileUri -State 'azureStorageUriRenewalSuccess'
                        if ($renewed.azureStorageUri) { $SasUri = $renewed.azureStorageUri }
                        $renewTimer.Restart()
                    }
                }
                $blockList = '<?xml version="1.0" encoding="utf-8"?><BlockList>' +
                             (($blockIds | ForEach-Object { "<Latest>$_</Latest>" }) -join '') +
                             '</BlockList>'
                Send-BlobPut -Uri "$SasUri&comp=blocklist" -Body $blockList | Out-Null
                Write-Progress -Activity 'Uploading content to Intune' -Completed
            }
            finally { $stream.Dispose() }
        }

        # --- The app a package folder was published as ----------------------------------
        # After a publish, app.json remembers the app it became, per tenant:
        #   "intune": { "<tenant id>": { "appId": "...", "displayName": "<as it was published>" } }
        # The next run goes to that app even when it has been renamed in the portal since — a
        # lookup by name finds nothing then, and -Update would create a second app beside it. A
        # copied folder takes the record along, which is the point for the next release of the
        # same app. But a folder copied to start another app takes it along too, so once app.json
        # carries another name than the one it was published under, the record is only followed
        # on -AppId. @{ AppId; DisplayName } or $null.
        function Get-PublishedRecord {
            param($Manifest, [string]$Tenant)
            if (-not $Tenant) { return $null }
            $entry = $Manifest.intune.$Tenant
            if ($entry -and "$($entry.appId)".Trim()) {
                [pscustomobject]@{ AppId = "$($entry.appId)".Trim(); DisplayName = "$($entry.displayName)".Trim() }
            }
        }

        # Written into app.json when it says something new: the rest of the file is left as it was
        # read, and a file that cannot be written is a warning — the app is published either way
        function Save-PublishedRecord {
            param([string]$ManifestFile, [string]$Tenant, [string]$Id, [string]$DisplayName, $Current)
            if (-not $ManifestFile -or -not $Tenant -or -not $Id) { return }
            if ($Current -and $Current.AppId -eq $Id -and $Current.DisplayName -eq $DisplayName) { return }
            try {
                $json = Get-Content -LiteralPath $ManifestFile -Raw | ConvertFrom-Json -AsHashtable
                if ($json['intune'] -isnot [System.Collections.IDictionary]) { $json['intune'] = [ordered]@{} }
                $json['intune'][$Tenant] = [ordered]@{ appId = $Id; displayName = $DisplayName }
                ($json | ConvertTo-Json -Depth 20) | Set-Content -LiteralPath $ManifestFile -Encoding UTF8
                Write-Host "  app.json now remembers this package as app $Id, for the next update."
            }
            catch {
                Write-Warning ("Published, but app.json could not be told which app it became ($($_.Exception.Message)). " +
                               'The next update finds the app by its name, as before.')
            }
        }

        # Create or update? One answer for both app types: the app named by -AppId, the app
        # app.json remembers being published as, the one app of this name and type, or none.
        # Without -Update an existing app stops the run, so nobody creates a duplicate by
        # publishing twice. -AppId names the app to update, so it contradicts
        # -AllowDuplicateName exactly as -Update does.
        function Find-PublishTarget {
            param([string]$DisplayName, [string]$ODataType, [string]$TypeLabel, $Record)
            if (($Update -or $AppId) -and $AllowDuplicateName) {
                $named = if ($AppId) { '-AppId' } else { '-Update' }
                throw "$named and -AllowDuplicateName contradict each other: one replaces the app that is already there, the other creates a second one. Pick one."
            }
            if ($AppId) {
                try { $found = Invoke-MgGraphRequest -Method GET -Uri "$graphBase/deviceAppManagement/mobileApps/$AppId" }
                catch { throw "No app with id '$AppId' could be read in Intune: $($_.Exception.Message)" }
                if ("$($found.'@odata.type')" -ne "#microsoft.graph.$ODataType") {
                    throw "App '$AppId' is $($found.'@odata.type'), not $TypeLabel — refusing to touch it."
                }
                return $found
            }
            if ($AllowDuplicateName) { return $null }

            if ($Record) {
                if ($Record.DisplayName -and $Record.DisplayName -ne $DisplayName) {
                    throw ("app.json says '$DisplayName', but this package was published as '$($Record.DisplayName)' (app $($Record.AppId)). " +
                           "If it is that app under a new name, pass -AppId $($Record.AppId) once. If the folder was copied to make another app, " +
                           'take the "intune" block out of app.json. Nothing was created.')
                }
                $found = $null
                try { $found = Invoke-MgGraphRequest -Method GET -Uri "$graphBase/deviceAppManagement/mobileApps/$($Record.AppId)" -ErrorAction Stop }
                catch {
                    if (Test-GraphForbidden $_) { throw (Get-GraphForbiddenMessage -Action "read the app this package was published as ($($Record.AppId))") }
                    if ("$_" -notmatch '\b404\b|NotFound|does not exist') {
                        throw "Could not read app $($Record.AppId), which this package was published as: $($_.Exception.Message) Nothing was created."
                    }
                    Write-Warning "This package was published as app $($Record.AppId), which Intune no longer has; it is looked up by its name instead."
                }
                if ($found) {
                    if ("$($found.'@odata.type')" -ne "#microsoft.graph.$ODataType") {
                        throw "App $($Record.AppId), which this package was published as, is $($found.'@odata.type'), not $TypeLabel. Nothing was created."
                    }
                    if (-not $Update) {
                        throw ("This package was published before, as '$($found.displayName)' ($($Record.AppId)). Pass -Update to give that app " +
                               'this content, or -AllowDuplicateName to create a second app. Nothing was created.')
                    }
                    if ("$($found.displayName)" -ne $DisplayName) {
                        Write-Host "  This package was published as app $($Record.AppId), which is called '$($found.displayName)' in Intune now."
                    }
                    return $found
                }
            }

            $nameFilter = "isof('microsoft.graph.$ODataType') and displayName eq '$($DisplayName -replace "'", "''")'"
            $existingApps = @()
            $lookupError  = $null
            try {
                $existingApps = @((Invoke-MgGraphRequest -Method GET -Uri (
                    "$graphBase/deviceAppManagement/mobileApps?`$filter=" + [Uri]::EscapeDataString($nameFilter))).value)
            }
            catch {
                if (Test-GraphForbidden $_) { throw (Get-GraphForbiddenMessage -Action "list its apps for '$DisplayName'") }
                $lookupError = $_.Exception.Message
            }

            # A check that cannot be performed is not a check that passed. This used to be a
            # warning, and the run then carried on as though Intune held no app of this name:
            # without -Update that creates the duplicate the check exists to prevent, and with
            # -Update it creates a second app instead of updating the first — so the existing
            # app keeps its assignments and its old content, and no device sees the new version.
            # Graph throttling on a filtered mobileApps query is the ordinary way to get here,
            # and retrying costs nothing. -AllowDuplicateName is the way to say the answer
            # does not matter; it skips this whole check.
            if ($lookupError) {
                throw ("Could not ask Intune whether an app named '$DisplayName' already exists: $lookupError " +
                       'Nothing was created, because the answer decides whether this run creates an app or updates ' +
                       'one. Retry, pass -AppId to name the app to update, or pass -AllowDuplicateName if a second ' +
                       'app of this name is what you want.')
            }
            if ($existingApps.Count -gt 1) {
                $candidates = @($existingApps | ForEach-Object { "$($_.id) (v$($_.displayVersion))" }) -join ', '
                throw ("Intune has $($existingApps.Count) apps named '$DisplayName': $candidates. " +
                       'There is no way to tell which one this package belongs to — pass -AppId to name one, ' +
                       'or give this package a unique display name.')
            }
            if ($existingApps.Count -eq 1) {
                if (-not $Update) {
                    throw ("Intune already has an app named '$DisplayName' (v$($existingApps[0].displayVersion), id $($existingApps[0].id)). " +
                           'Publishing was stopped so you do not create a duplicate. Pass -Update to replace that app''s content with ' +
                           'this package, change the display name (for example add the version), or pass -AllowDuplicateName to create a second app.')
                }
                return $existingApps[0]
            }
            $null
        }

        # --- WinGet packages -------------------------------------------------------------
        # An app.json with a winget block was written by New-WinGetPackage. Before anything is
        # created, the organisation's choice of sources is checked again here — whoever runs
        # this, from the studio or from a pipeline — and the scripts and commands are compared
        # with what New-WinGetPackage would write for that block, because a script changed by
        # hand can install from anywhere whatever the command line says. Where the organisation
        # restricts the sources that is a stop; otherwise it is a warning.
        function Assert-WinGetManifest {
            param($Manifest, [string]$ManifestDir)
            $engine = Join-Path -Path $PSScriptRoot -ChildPath 'New-WinGetPackage.ps1'
            if (-not (Test-Path -LiteralPath $engine)) {
                throw "This is a WinGet package, and New-WinGetPackage.ps1 is needed next to this script to check it: $engine"
            }
            $winget = $Manifest.winget
            $check = & {
                param($EnginePath, $Folder, $WinGetBlock, $InstallCommand, $UninstallCommand)
                . $EnginePath
                $policy = Get-PackwrightPolicy
                $asTable = $WinGetBlock | ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable
                $commands = if ($asTable['delivery'] -ne 'store') { Get-WinGetCommandLine -WinGet $asTable } else { $null }
                [pscustomobject]@{
                    Refusal    = Get-WinGetSourceRefusal -Source "$($asTable['source'])" -Policy $policy
                    Restricted = [bool]$policy.Restricted
                    PolicyPath = $policy.Path
                    Problems   = @($policy.Problems)
                    Scripts    = @(if ($asTable['delivery'] -ne 'store') { Get-WinGetScriptState -Folder $Folder })
                    Commands   = @(if ($commands) {
                        foreach ($pair in @(@{ Name = 'install'; Expected = $commands.Install; Actual = $InstallCommand },
                                            @{ Name = 'uninstall'; Expected = $commands.Uninstall; Actual = $UninstallCommand })) {
                            if (("$($pair.Actual)" -replace '\s+', ' ').Trim() -ne ($pair.Expected -replace '\s+', ' ').Trim()) { $pair.Name }
                        }
                    })
                }
            } $engine $ManifestDir $winget $Manifest.installCommandLine $Manifest.uninstallCommandLine
            foreach ($problem in $check.Problems) { Write-Warning $problem }
            if ($check.Refusal) { throw "$($check.Refusal) Nothing was created." }
            $findings = @(
                $check.Scripts | Where-Object { $_.State -in 'edited', 'missing' } | ForEach-Object { $_.Detail }
                $check.Commands | ForEach-Object { "The $_ command in app.json is not the one the WinGet settings give (it was edited by hand)." }
            )
            if ($findings -and $check.Restricted) {
                throw (($findings -join ' ') + " Your organisation restricts the WinGet sources ($(Split-Path -Leaf $check.PolicyPath)), " +
                       'so only scripts and commands Packwright wrote are published. Refresh the scripts in Packwright. Nothing was created.')
            }
            foreach ($finding in $findings) { Write-Warning $finding }
            foreach ($old in @($check.Scripts | Where-Object { $_.State -eq 'outdated' })) {
                Write-Warning "$($old.Detail) Refresh the scripts in Packwright to get the current ones."
            }
        }

        # --- Dependencies -----------------------------------------------------------------
        # Resolved before anything is created, so a missing dependency stops the run instead of
        # leaving an app behind that cannot install. Intune counts every app that shares a
        # dependency into one graph of at most 100 apps, the shared one included — which is the
        # ceiling a dependency used by every WinGet app runs into.
        function Resolve-AppDependency {
            param($Manifest)
            @(foreach ($dependency in @($Manifest.dependencies)) {
                if (-not $dependency) { continue }
                $target = $null
                if ($dependency.appId) {
                    try { $target = Invoke-MgGraphRequest -Method GET -Uri "$graphBase/deviceAppManagement/mobileApps/$($dependency.appId)" }
                    catch { throw "The dependency $($dependency.appId) could not be read in Intune: $($_.Exception.Message)" }
                }
                elseif ($dependency.displayName) {
                    $filter = "isof('microsoft.graph.win32LobApp') and displayName eq '$("$($dependency.displayName)" -replace "'", "''")'"
                    try {
                        $found = @((Invoke-MgGraphRequest -Method GET -Uri (
                            "$graphBase/deviceAppManagement/mobileApps?`$filter=" + [Uri]::EscapeDataString($filter))).value)
                    }
                    catch { throw "Could not ask Intune for the dependency '$($dependency.displayName)': $($_.Exception.Message) Nothing was created." }
                    if ($found.Count -eq 0) {
                        throw ("This app depends on '$($dependency.displayName)', and Intune has no Win32 app of that name. " +
                               'Publish it first (for WinGet apps: the WinGet runtime package). Nothing was created.')
                    }
                    if ($found.Count -gt 1) {
                        throw ("Intune has $($found.Count) Win32 apps named '$($dependency.displayName)', so the dependency is ambiguous. " +
                               'Give the dependency an appId in app.json. Nothing was created.')
                    }
                    $target = $found[0]
                }
                else { throw 'A dependency in app.json needs an appId or a displayName.' }
                if ("$($target.'@odata.type')" -ne '#microsoft.graph.win32LobApp') {
                    throw "The dependency $($target.displayName) is $($target.'@odata.type'); Intune only lets a Win32 app depend on Win32 apps."
                }
                $parents = 0
                try {
                    $parents = @((Invoke-MgGraphRequest -Method GET -Uri ("$graphBase/deviceAppManagement/mobileApps/$($target.id)/relationships?`$filter=" +
                                 [Uri]::EscapeDataString("targetType eq 'parent'"))).value).Count
                }
                catch { }
                if ($parents -ge 98) {
                    throw ("$parents apps already depend on '$($target.displayName)'. Intune counts every app that shares a dependency into one graph " +
                           'of at most 100 apps, so this one would not fit. Link the WinGet runtime with a requirement rule instead ' +
                           '(runtimeLink "requirement" in Packwright.policy.json). Nothing was created.')
                }
                [pscustomobject]@{ Id = $target.id; Name = $target.displayName; AutoInstall = ($dependency.autoInstall -ne $false) }
            })
        }

        # updateRelationships replaces every relationship the app has, supersedence included. So
        # what the app already depends on or supersedes is read first and sent back with it.
        function Set-AppDependency {
            param([string]$TargetAppId, [object[]]$Dependencies)
            $existing = @((Invoke-MgGraphRequest -Method GET -Uri "$graphBase/deviceAppManagement/mobileApps/$TargetAppId/relationships").value)
            $relationships = @(
                foreach ($relationship in $existing) {
                    if ("$($relationship.targetType)" -ne 'child') { continue }   # other apps' relationships to this one
                    $type = "$($relationship.'@odata.type')"
                    if ($type -eq '#microsoft.graph.mobileAppDependency' -and $relationship.targetId -in $Dependencies.Id) { continue }
                    $kept = [ordered]@{ '@odata.type' = $type; targetId = $relationship.targetId }
                    if ($relationship.dependencyType)   { $kept.dependencyType = $relationship.dependencyType }
                    if ($relationship.supersedenceType) { $kept.supersedenceType = $relationship.supersedenceType }
                    $kept
                }
                foreach ($dependency in $Dependencies) {
                    [ordered]@{
                        '@odata.type'  = '#microsoft.graph.mobileAppDependency'
                        targetId       = $dependency.Id
                        dependencyType = $(if ($dependency.AutoInstall) { 'autoInstall' } else { 'detect' })
                    }
                }
            )
            Invoke-MgGraphRequest -Method POST -Uri "$graphBase/deviceAppManagement/mobileApps/$TargetAppId/updateRelationships" `
                -Body (@{ relationships = $relationships } | ConvertTo-Json -Depth 6) -ContentType 'application/json' | Out-Null
        }

        # The parts of app.json both app types share
        function Add-CommonAppProperty {
            param($Body, $Manifest, [string]$ManifestDir)
            foreach ($field in 'informationUrl', 'privacyInformationUrl', 'developer', 'owner', 'notes') {
                if ("$($Manifest.$field)".Trim()) { $Body[$field] = "$($Manifest.$field)".Trim() }
            }
            # Shown among the featured apps in the Company Portal; left as Intune has it unless said
            if ($Manifest.isFeatured -is [bool]) { $Body.isFeatured = $Manifest.isFeatured }
            # Scope tags, for an account whose Intune role is limited to some of them: without one
            # of its tags the app is created under Default, which such an account may not touch
            $scopeTags = @($Manifest.roleScopeTagIds | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
            if ($scopeTags) {
                $notNumbers = @($scopeTags | Where-Object { $_ -notmatch '^\d+$' })
                if ($notNumbers) { throw "roleScopeTagIds in app.json are the tags' ids, numbers such as ""3"" - not $($notNumbers -join ', ')." }
                $Body.roleScopeTagIds = $scopeTags
            }
            if ($Manifest.icon) {
                $iconPath = $Manifest.icon
                if ($ManifestDir -and -not [IO.Path]::IsPathRooted($iconPath)) {
                    $iconPath = Join-Path -Path $ManifestDir -ChildPath $iconPath
                }
                if (Test-Path -LiteralPath $iconPath) {
                    $mime = if ($iconPath -match '\.jpe?g$') { 'image/jpeg' } else { 'image/png' }
                    $Body.largeIcon = @{
                        '@odata.type' = '#microsoft.graph.mimeContent'
                        type          = $mime
                        value         = [Convert]::ToBase64String([IO.File]::ReadAllBytes($iconPath))
                    }
                }
                else { Write-Warning "Icon not found, skipping: $iconPath" }
            }
        }

        # --- What Intune holds, next to what this run sends ------------------------------
        # Before an update: the settings it is about to change, which under -WhatIf is all it
        # does. After any publish: the app read back, so a setting Intune did not take is said
        # now instead of found out on the devices. Only what the body names is compared, and in
        # it only the fields it names: Intune adds its own (maxRunTimeInMinutes, dates, counts),
        # and those are not changes. A field Intune does not return at all, such as the
        # @odata.type of an icon, is not one it keeps. Lists compare in any order, line endings
        # and trailing blanks are not text, and an empty value is no value.

        # A field of an object or a dictionary. A list stays a list: returned bare, one with a
        # single element would arrive as the element itself.
        function Get-AppField {
            param($Object, [string]$Name)
            $value = $null
            if ($Object -is [System.Collections.IDictionary]) { $value = $Object[$Name] }
            elseif ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { $value = $Object.PSObject.Properties[$Name].Value }
            if ($value -is [System.Collections.IList]) { return , $value }
            $value
        }

        function Test-AppFieldPresent {
            param($Object, [string]$Name)
            if ($Object -is [System.Collections.IDictionary]) { return $Object.Contains($Name) }
            $null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]
        }

        function Get-AppFieldName {
            param($Object)
            if ($Object -is [System.Collections.IDictionary]) { return @($Object.Keys) }
            @($Object.PSObject.Properties.Name)
        }

        function Test-AppRecord {
            param($Value)
            $Value -is [System.Collections.IDictionary] -or $Value -is [System.Management.Automation.PSCustomObject]
        }

        function Test-SameAppValue {
            param($Sent, $Held)
            if ($null -eq $Sent -or ($Sent -is [string] -and -not $Sent)) { return $null -eq $Held -or "$Held" -eq '' }
            if ($Sent -is [string]) {
                return $Held -is [string] -and
                       (($Sent -replace '\r\n', "`n").TrimEnd() -ceq ($Held -replace '\r\n', "`n").TrimEnd())
            }
            if (Test-AppRecord $Sent) {
                if (-not (Test-AppRecord $Held)) { return $false }
                foreach ($name in Get-AppFieldName $Sent) {
                    if (-not (Test-AppFieldPresent $Held $name)) { continue }
                    if (-not (Test-SameAppValue (Get-AppField $Sent $name) (Get-AppField $Held $name))) { return $false }
                }
                return $true
            }
            if ($Sent -is [System.Collections.IEnumerable]) {
                $unmatched = [System.Collections.ArrayList]::new(@($Held | Where-Object { $null -ne $_ }))
                $wanted = @($Sent | Where-Object { $null -ne $_ })
                if ($wanted.Count -ne $unmatched.Count) { return $false }
                # Each element sent matched by one Intune holds, whatever the order
                foreach ($element in $wanted) {
                    $match = -1
                    for ($i = 0; $i -lt $unmatched.Count; $i++) {
                        if (Test-SameAppValue $element $unmatched[$i]) { $match = $i; break }
                    }
                    if ($match -lt 0) { return $false }
                    $unmatched.RemoveAt($match)
                }
                return $true
            }
            # Numbers and true/false: 1707 sent as Int32 comes back as Int64
            "$Sent" -eq "$Held"
        }

        # What Intune holds, cut to the fields that were sent, so a difference shows only them
        function Select-AppShape {
            param($Held, $Sent)
            if ((Test-AppRecord $Held) -and (Test-AppRecord $Sent)) {
                $shaped = [ordered]@{}
                foreach ($name in Get-AppFieldName $Sent) {
                    if (Test-AppFieldPresent $Held $name) { $shaped[$name] = Select-AppShape (Get-AppField $Held $name) (Get-AppField $Sent $name) }
                }
                return $shaped
            }
            if ($Held -is [System.Collections.IList] -and $Sent -is [System.Collections.IList]) {
                $shape = @($Sent | Where-Object { Test-AppRecord $_ }) | Select-Object -First 1
                return , @(foreach ($element in $Held) { Select-AppShape $element $shape })
            }
            $Held
        }

        # A value short enough for one line: a script or an icon by its size and a fingerprint,
        # since base64 says nothing to whoever reads it, and the odata type by its last part
        function ConvertTo-ShortAppValue {
            param($Value)
            if (Test-AppRecord $Value) {
                $short = [ordered]@{}
                foreach ($name in Get-AppFieldName $Value) {
                    $field = Get-AppField $Value $name
                    if ($name -in 'scriptContent', 'value' -and $field -is [string] -and $field.Length -gt 64) {
                        $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes($field)))
                        $short[$name] = '{0:N1} KB #{1}' -f ($field.Length * 3 / 4 / 1KB), $hash.Substring(0, 8).ToLowerInvariant()
                    }
                    elseif ($name -eq '@odata.type') { $short[$name] = "$field" -replace '^#microsoft\.graph\.', '' }
                    else { $short[$name] = ConvertTo-ShortAppValue $field }
                }
                return $short
            }
            if ($Value -is [System.Collections.IList]) { return , @(foreach ($element in $Value) { ConvertTo-ShortAppValue $element }) }
            $Value
        }

        function Format-AppValue {
            param($Value)
            if ($null -eq $Value -or "$Value" -eq '') { return '(none)' }
            $text = if ($Value -is [string]) { "'" + ($Value -replace '\s*\r?\n\s*', ' / ').Trim() + "'" }
                    else { ConvertTo-Json -InputObject (ConvertTo-ShortAppValue $Value) -Compress -Depth 10 }
            if ($text.Length -gt 110) { $text = $text.Substring(0, 107) + '...' }
            $text
        }

        # app.json's words for Intune's, so a difference says what to change in app.json
        $appJsonNames = @{
            displayVersion = 'version'; largeIcon = 'icon'; detectionRules = 'detection'; requirementRules = 'requirements'
            allowedArchitectures = 'architecture'; minimumSupportedWindowsRelease = 'minimumWindowsRelease'
            installExperience = 'runAsAccount/restartBehavior/maxRunTimeInMinutes'; returnCodes = 'returnCodes'
            fileName = 'package file'; setupFilePath = 'setup file'; committedContentVersion = 'content version'
        }

        # The settings in $Sent that Intune holds otherwise: @{ Property; Intune; Sent } each
        function Compare-AppState {
            param($Sent, $Held)
            foreach ($name in Get-AppFieldName $Sent) {
                if ($name -eq '@odata.type' -or -not (Test-AppFieldPresent $Held $name)) { continue }
                $sentValue = Get-AppField $Sent $name
                $heldValue = Get-AppField $Held $name
                $same = if ($name -eq 'allowedArchitectures') {
                    # One set, in whatever order Intune lists it
                    (@("$sentValue" -split '[,\s]+' | Where-Object { $_ } | Sort-Object) -join ',') -eq
                    (@("$heldValue" -split '[,\s]+' | Where-Object { $_ } | Sort-Object) -join ',')
                }
                else { Test-SameAppValue $sentValue $heldValue }
                if (-not $same) {
                    [pscustomobject]@{
                        Property = $(if ($appJsonNames.ContainsKey($name)) { $appJsonNames[$name] } else { $name })
                        Intune   = Format-AppValue (Select-AppShape $heldValue $sentValue)
                        Sent     = Format-AppValue $sentValue
                    }
                }
            }
        }

        # The app as Intune has it now, or $null with a warning: not knowing what an update
        # changes is no reason to stop it
        function Get-IntuneAppState {
            param([string]$Id)
            try { Invoke-MgGraphRequest -Method GET -Uri "$graphBase/deviceAppManagement/mobileApps/$Id" -ErrorAction Stop }
            catch {
                Write-Warning "Could not read the app as Intune has it now, so the settings this changes are not listed: $($_.Exception.Message)"
                $null
            }
        }

        function Write-AppChange {
            param([object[]]$Changes, [switch]$ContentToo)
            if (-not $Changes) {
                Write-Host $(if ($ContentToo) { '  Intune already has every setting app.json gives; the content is what is new.' }
                             else { '  Intune already has every setting app.json gives.' })
                return
            }
            Write-Host '  Settings this changes in Intune (now -> app.json):'
            foreach ($change in $Changes) { Write-Host ("    {0}: {1} -> {2}" -f $change.Property, $change.Intune, $change.Sent) }
        }

        # After a publish: the app read back and held against what was sent. The app is
        # published either way, so a read that fails is a warning. @{ Verified; Differences },
        # Verified $null when the app could not be read.
        function Confirm-AppState {
            param([string]$Id, $Sent)
            $differences = @()
            for ($attempt = 1; $attempt -le 2; $attempt++) {
                try { $held = Invoke-MgGraphRequest -Method GET -Uri "$graphBase/deviceAppManagement/mobileApps/$Id" -ErrorAction Stop }
                catch {
                    Write-Warning "The app is published, but reading it back to check it failed: $($_.Exception.Message)"
                    return [pscustomobject]@{ Verified = $null; Differences = @() }
                }
                $differences = @(Compare-AppState -Sent $Sent -Held $held)
                if (-not $differences -or $attempt -eq 2) { break }
                Start-Sleep -Seconds 3   # one more look before calling it a difference
            }
            if ($differences) {
                foreach ($difference in $differences) {
                    Write-Warning "Intune holds another $($difference.Property) than was sent: $($difference.Intune) in Intune, $($difference.Sent) sent."
                }
            }
            else { Write-Host '  Read back from Intune: it holds every setting that was sent.' }
            [pscustomobject]@{ Verified = -not $differences; Differences = $differences }
        }

        # How the app a run goes to was found, for whoever reads the plan: the app named for this
        # run (-AppId, or the one a batch review chose), the one app.json remembers, or by name
        function Get-TargetSource {
            param($Target, $Record)
            if (-not $Target) { return '' }
            if ($AppId) { return 'AppId' }
            if ($Record -and "$($Target.id)" -eq $Record.AppId) { return 'Record' }
            'Name'
        }

        # An Intune Store app: nothing to build or upload. Intune itself installs the app through
        # its own copy of winget — which, unlike winget's command line, still works on devices
        # where the Microsoft Store app is blocked — detects it and keeps it current. Planned and
        # run as a Win32 app is: the plan finds the app and what an update changes, the run does it.
        function Get-StoreAppPlan {
            param($Manifest, [string]$ManifestDir, [string]$ManifestFile, [string]$SourceFolder)
            $winget = $Manifest.winget
            if ("$($winget.source)" -ne 'msstore' -or -not "$($winget.id)".Trim()) {
                throw "Only a Microsoft Store app can be published as an Intune Store app (app.json has source '$($winget.source)')."
            }
            $displayName = Get-FirstValue $Manifest.displayName $winget.packageName $winget.id
            $publisher = Get-FirstValue $Manifest.publisher 'Unknown'
            $runAs = Get-FirstValue $Manifest.runAsAccount 'system'
            $body = [ordered]@{
                '@odata.type'     = '#microsoft.graph.winGetApp'
                displayName       = $displayName
                description       = (Get-FirstValue $Manifest.description $displayName)
                publisher         = $publisher
                packageIdentifier = "$($winget.id)"
                installExperience = @{ '@odata.type' = '#microsoft.graph.winGetAppInstallExperience'; runAsAccount = $runAs }
            }
            Add-CommonAppProperty -Body $body -Manifest $Manifest -ManifestDir $ManifestDir

            $tenant = (Get-MgContext).TenantId
            $record = Get-PublishedRecord -Manifest $Manifest -Tenant $tenant
            $target = Find-PublishTarget -DisplayName $displayName -ODataType 'winGetApp' -TypeLabel 'an Intune Store app' -Record $record
            if ($target -and "$($target.packageIdentifier)" -and "$($target.packageIdentifier)" -ine "$($winget.id)") {
                throw ("The Intune Store app '$displayName' ($($target.id)) installs $($target.packageIdentifier), not $($winget.id). " +
                       'Intune cannot change that on an existing app — publish this one under another name. Nothing was changed.')
            }
            if ($MetadataOnly -and -not $target) {
                throw ("Intune has no Store app named '$displayName' to change. -MetadataOnly changes an app that is there; " +
                       'publish it without it first, or pass -AppId to name the app. Nothing was created.')
            }
            # Neither the package nor the install context can be changed on an existing app
            $patch = [ordered]@{ '@odata.type' = '#microsoft.graph.winGetApp' }
            foreach ($key in $body.Keys) { if ($key -notin '@odata.type', 'packageIdentifier', 'installExperience') { $patch[$key] = $body[$key] } }
            $current = $null
            $changes = @()
            if ($target) {
                $current = Get-IntuneAppState -Id $target.id
                if ($current) { $changes = @(Compare-AppState -Sent $patch -Held $current) }
            }
            [pscustomobject]@{
                PSTypeName    = 'Packwright.PublishPlan'
                Kind          = 'Store'
                Action        = $(if ($target) { 'Update' } else { 'Create' })
                SourceFolder  = $SourceFolder
                ManifestFile  = $ManifestFile
                ManifestDir   = $ManifestDir
                Manifest      = $Manifest
                Path          = $null
                DisplayName   = $displayName
                Version       = ''
                RunAs         = $runAs
                Body          = $body
                Patch         = $patch
                AppBody       = $(if ($target) { $patch } else { $body })
                Target        = $target
                FoundBy       = Get-TargetSource -Target $target -Record $record
                IsUpdate      = [bool]$target
                MetadataOnly  = [bool]$MetadataOnly
                Current       = $current
                Changes       = @($changes)
                Record        = $record
                Tenant        = $tenant
                ProcessTarget = "$displayName ($($winget.id))"
                ProcessAction = $(if ($target) { "Update Intune Store app $($target.id) in tenant $tenant" } else { "Create Intune Store app in tenant $tenant" })
            }
        }

        function Invoke-StoreAppPlan {
            param($Plan)
            $displayName  = $Plan.DisplayName
            $target       = $Plan.Target
            $patch        = $Plan.Patch
            $body         = $Plan.Body
            $tenant       = $Plan.Tenant
            $record       = $Plan.Record
            $ManifestFile = $Plan.ManifestFile
            $winget       = $Plan.Manifest.winget
            if ($target) {
                Invoke-MgGraphRequest -Method PATCH -Uri "$graphBase/deviceAppManagement/mobileApps/$($target.id)" `
                    -Body ($patch | ConvertTo-Json -Depth 10) -ContentType 'application/json' | Out-Null
                $storeAppId = $target.id
                Write-Host "  Done. The Intune Store app '$displayName' was updated; assignments were left as they were." -ForegroundColor Green
            }
            else {
                Write-Host "Creating the Intune Store app '$displayName' ($($winget.id))..."
                $created = $null; $createError = $null
                try {
                    $created = Invoke-MgGraphRequest -Method POST -Uri "$graphBase/deviceAppManagement/mobileApps" `
                                   -Body ($body | ConvertTo-Json -Depth 10) -ContentType 'application/json' -ErrorAction Stop -ErrorVariable createError
                }
                catch { if (Test-GraphForbidden $_) { throw (Get-GraphForbiddenMessage -Action "create '$displayName'") }; throw }
                $storeAppId = $created.id
                if ([string]::IsNullOrWhiteSpace($storeAppId)) {
                    if (Test-GraphForbidden $createError) { throw (Get-GraphForbiddenMessage -Action "create '$displayName'") }
                    throw "Intune returned no app id for '$displayName' — the app was not created."
                }
                Write-Host ("  Done. '$displayName' is published as an Intune Store app (no assignments yet). Intune takes a few minutes " +
                            'to fetch it from the Store before it can be assigned.') -ForegroundColor Green
            }
            $check = Confirm-AppState -Id $storeAppId -Sent $(if ($target) { $patch } else { $body })
            Save-PublishedRecord -ManifestFile $ManifestFile -Tenant $tenant -Id $storeAppId -DisplayName $displayName -Current $record
            [pscustomobject]@{
                Action         = if ($target) { 'Updated' } else { 'Created' }
                AppId          = $storeAppId
                DisplayName    = $displayName
                Version        = ''
                ContentVersion = ''
                TenantId       = $tenant
                PortalUrl      = "https://intune.microsoft.com/#view/Microsoft_Intune_Apps/SettingsMenu/~/0/appId/$storeAppId"
                AppType        = 'winGetApp'
                Verified       = $check.Verified
                Differences    = $check.Differences
            }
        }

        # --- One package: the plan, and the run ------------------------------------------
        # Everything up to the point where Intune is changed is the plan: app.json read and
        # checked, the folder built, the app it goes to found, and the settings an update
        # changes worked out. Nothing in Intune is changed by it, which is why -WhatIf is the
        # plan alone and why a batch can plan every package before anyone is asked about any of
        # them. The run then does what the plan says: what was reviewed is what is published.
        # -TargetAppId is -AppId for this one package - the app a batch review chose for it -
        # and -QuietBuild keeps the build to its log file while a batch plans several.
        function Get-PublishPlan {
            param([string]$Path, [string]$SourceFolder, [string]$ManifestPath, [string]$TargetAppId, [switch]$QuietBuild)
            # A local $AppId, which Find-PublishTarget takes the app from; -AppId given to the
            # whole run stays as it is for the next package
            if ($TargetAppId) { $AppId = $TargetAppId }

            # .ProviderPath, never .Path — see the note in Build-IntuneWinApp.ps1 on UNC paths
            if ($Path) { $Path = (Resolve-Path -LiteralPath $Path).ProviderPath }

            # --- Locate and read manifest (app.json) ---
            $manifest     = $null
            $manifestDir  = $null
            $manifestFile = $null
            $candidates   = @()
            if ($ManifestPath)  { $candidates += $ManifestPath }
            if ($SourceFolder)  { $candidates += (Join-Path -Path $SourceFolder -ChildPath 'app.json') }
            if ($Path)          { $candidates += (Join-Path -Path (Split-Path -Path $Path -Parent) -ChildPath 'app.json') }
            foreach ($candidate in $candidates) {
                if ($candidate -and (Test-Path -LiteralPath $candidate)) {
                    $resolved     = (Resolve-Path -LiteralPath $candidate).ProviderPath
                    $manifest     = Get-Content -LiteralPath $resolved -Raw | ConvertFrom-Json
                    $manifestDir  = Split-Path -Path $resolved -Parent
                    $manifestFile = $resolved
                    Write-Host "Using manifest: $resolved"
                    break
                }
            }
            if ($ManifestPath -and -not $manifest) {
                throw "Manifest not found: $ManifestPath"
            }
            # What app.json says that cannot be right stops the run before anything is built or
            # created; a key nobody reads is said, since its setting would be left out unnoticed
            $manifestProblems = @(Get-ManifestProblem -Manifest $manifest)
            foreach ($problem in @($manifestProblems | Where-Object { $_.Severity -eq 'Warn' })) { Write-Warning $problem.Message }
            $manifestBlocks = @($manifestProblems | Where-Object { $_.Severity -eq 'Block' })
            if ($manifestBlocks) { throw ('Not published: ' + (($manifestBlocks | ForEach-Object { $_.Message }) -join ' ') + ' Nothing was created or changed.') }

            # A WinGet package is checked against the organisation's sources first of all, and an
            # Intune Store app has nothing to upload: it is published from app.json alone
            if ($manifest.winget) { Assert-WinGetManifest -Manifest $manifest -ManifestDir $manifestDir }
            if ("$($manifest.winget.delivery)" -eq 'store') {
                if ($Path) {
                    throw "app.json describes an Intune Store app, which has no content to upload. Publish it with -ManifestPath alone, without '$Path'."
                }
                return Get-StoreAppPlan -Manifest $manifest -ManifestDir $manifestDir -ManifestFile $manifestFile -SourceFolder $SourceFolder
            }
            # One command for all of it: a package folder given without its .intunewin is built first,
            # by Build-IntuneWinApp.ps1 beside this script, and what that built is published. Built
            # under -WhatIf too: that writes the .intunewin and nothing else, and what an update would
            # change is read out of it.
            if (-not $Path -and -not $MetadataOnly -and $SourceFolder) {
                $buildScript = Join-Path -Path $PSScriptRoot -ChildPath 'Build-IntuneWinApp.ps1'
                if (-not (Test-Path -LiteralPath $buildScript)) {
                    throw "No .intunewin was given (-Path), and Build-IntuneWinApp.ps1 is not next to this script to build $SourceFolder with."
                }
                Write-Host "Building $SourceFolder first..."
                $buildArguments = @{ SourceFolder = $SourceFolder; PassThru = $true; WhatIf = $false; Confirm = $false }
                if ($QuietBuild) { $buildArguments.Quiet = $true }
                $built = @(& $buildScript @buildArguments) | Where-Object { $_.IntuneWinFile } | Select-Object -Last 1
                if (-not $built) { throw "Building $SourceFolder gave no .intunewin to publish. Nothing was created." }
                $Path = $built.IntuneWinFile
            }
            if (-not $Path -and -not $MetadataOnly) {
                throw ('Path is required: the .intunewin file to publish, or -SourceFolder to build it first. Only an app.json for an ' +
                       'Intune Store app is published without one, and -MetadataOnly needs none.')
            }
            if (-not $Path -and -not $manifest) {
                throw '-MetadataOnly without the .intunewin takes the settings from app.json: pass -SourceFolder (the package folder) or -ManifestPath.'
            }
            # -MetadataOnly needs no .intunewin. Without one, the folder app.json is in says which
            # file the package installs from (Select-SetupFile, as Build chooses it), and what only
            # the package could tell is left as Intune has it, since the content it belongs with stays.
            $meta          = if ($Path) { Get-IntuneWinMetadata -FilePath $Path }
            $packageFolder = if ($SourceFolder) { $SourceFolder } elseif (-not $Path) { $manifestDir }

            $setupFile = if ($meta) { $meta.SetupFile }
                         elseif ($packageFolder) { (Select-SetupFile -Folder $packageFolder -InstallCommand "$($manifest.installCommandLine)").SetupFile }
            $isPsadt   = ($setupFile -ieq 'Invoke-AppDeployToolkit.exe')
            $msiInfo   = $meta.MsiInfo
            # The MSI the package holds: the setup file's, as the .intunewin recorded it, or else the
            # one MSI in the package folder — PSADT keeps it under Files\ (Find-PackageProductCode)
            $packageCode = Get-FirstValue $msiInfo.MsiProductCode $(if ($packageFolder) { Find-PackageProductCode -Folder $packageFolder -SetupFile $setupFile })

            # PSADT packages: read AppVendor/AppName/AppVersion from the $adtSession block in
            # Invoke-AppDeployToolkit.ps1 (requires SourceFolder, i.e. piping from the build or
            # passing it explicitly). Empty values in the template are ignored.
            $psadtMeta = if ($isPsadt -and $packageFolder) { Get-PsadtMetadata -Folder $packageFolder } else { @{} }
            if ($psadtMeta.Count -gt 0) {
                Write-Host ("PSADT metadata: " + (($psadtMeta.GetEnumerator() | Sort-Object Key | ForEach-Object { "$($_.Key)='$($_.Value)'" }) -join ', '))
            }

            # --- Resolve app properties (manifest > PSADT > MSI metadata > defaults) ---
            $displayName = Get-FirstValue $manifest.displayName $psadtMeta.AppName $meta.Name ([IO.Path]::GetFileNameWithoutExtension($Path))
            if (-not $displayName) { throw "app.json in $manifestDir has no displayName, and without the .intunewin there is nothing else to name the app by." }
            $publisher   = Get-FirstValue $manifest.publisher $psadtMeta.AppVendor $msiInfo.MsiPublisher
            if (-not $publisher) {
                $publisher = 'Unknown'
                Write-Warning "No publisher found for '$displayName' — using 'Unknown'. Set 'publisher' in app.json or AppVendor in the PSADT script."
            }
            $version     = Get-FirstValue $manifest.version $psadtMeta.AppVersion $msiInfo.MsiProductVersion

            # What app.json leaves out is filled in as the studio and Test-IntuneWinApp fill it in
            # (Get-SetupCommand): the standard PSADT commands, msiexec for an MSI, a script and the
            # Uninstall script beside it. Never a vendor .exe's switches — those are a guess.
            $derived      = Get-SetupCommand -Setup $setupFile -Folder $packageFolder -ProductCode $packageCode
            $installCmd   = Get-FirstValue $manifest.installCommandLine $derived.Install
            $uninstallCmd = Get-FirstValue $manifest.uninstallCommandLine $derived.Uninstall
            if ($Path -and (-not $installCmd -or -not $uninstallCmd)) {
                throw "Cannot derive install/uninstall command lines for '$displayName'. Add installCommandLine/uninstallCommandLine to app.json."
            }

            # --- Detection rules ---
            $detection = $manifest.detection
            $detectionRule = $null
            if ($detection) {
                switch ($detection.type) {
                    'msi' {
                        $productCode = Get-FirstValue $detection.productCode $packageCode
                        # Without the package there is no product code to take; the rule stays as it is
                        if ($productCode -or $Path) {
                            $detectionRule = @{
                                '@odata.type'          = '#microsoft.graph.win32LobAppProductCodeDetection'
                                productCode            = $productCode
                                productVersionOperator = 'notConfigured'
                                productVersion         = $null
                            }
                        }
                    }
                    'file' {
                        $detectionRule = @{
                            '@odata.type'        = '#microsoft.graph.win32LobAppFileSystemDetection'
                            path                 = $detection.path
                            fileOrFolderName     = $detection.fileOrFolderName
                            check32BitOn64System = [bool]$detection.check32BitOn64System
                            detectionType        = (Get-FirstValue $detection.detectionType 'exists')
                            operator             = (Get-FirstValue $detection.operator 'notConfigured')
                            detectionValue       = $detection.detectionValue
                        }
                    }
                    'registry' {
                        $detectionRule = @{
                            '@odata.type'        = '#microsoft.graph.win32LobAppRegistryDetection'
                            keyPath              = $detection.keyPath
                            valueName            = $detection.valueName
                            check32BitOn64System = [bool]$detection.check32BitOn64System
                            detectionType        = (Get-FirstValue $detection.detectionType 'exists')
                            operator             = (Get-FirstValue $detection.operator 'notConfigured')
                            detectionValue       = $detection.detectionValue
                        }
                    }
                    'script' {
                        $scriptPath = $detection.scriptFile
                        if ($manifestDir -and -not [IO.Path]::IsPathRooted($scriptPath)) {
                            $scriptPath = Join-Path -Path $manifestDir -ChildPath $scriptPath
                        }
                        if (-not (Test-Path -LiteralPath $scriptPath)) { throw "Detection script not found: $scriptPath" }
                        $detectionRule = @{
                            '@odata.type'         = '#microsoft.graph.win32LobAppPowerShellScriptDetection'
                            enforceSignatureCheck = [bool]$detection.enforceSignatureCheck
                            runAs32Bit            = [bool]$detection.runAs32Bit
                            scriptContent         = [Convert]::ToBase64String([IO.File]::ReadAllBytes($scriptPath))
                        }
                    }
                    default { throw "Unknown detection type '$($detection.type)' in manifest (expected msi/file/registry/script)." }
                }
            }
            elseif ($msiInfo) {
                $detectionRule = @{
                    '@odata.type'          = '#microsoft.graph.win32LobAppProductCodeDetection'
                    productCode            = $msiInfo.MsiProductCode
                    productVersionOperator = 'notConfigured'
                    productVersion         = $null
                }
            }
            elseif ($Path) {
                throw "No detection rule for '$displayName'. Non-MSI packages need a 'detection' block in app.json (type: file/registry/script) — a registry rule on the app's uninstall key (DisplayVersion, operator greaterThanOrEqual) is usually the most robust for .exe installers."
            }

            # Intune accepts '1607'-style build numbers or 'Windows10_22H2'/'Windows11_22H2';
            # anything else (e.g. bare '22H2') is rejected with 400 Unknown MinimumSupportedWindowsRelease
            $minOsRelease = Get-FirstValue $manifest.minimumWindowsRelease '1607'
            if ($minOsRelease -notmatch '^(\d{4}|Windows1[01]_\d{2}H\d)$') {
                Write-Warning "minimumWindowsRelease '$minOsRelease' looks invalid — Intune expects e.g. '1607', 'Windows10_22H2' or 'Windows11_22H2'. The create call will likely fail."
            }

            # --- Build the win32LobApp body ---
            # Without new content (-MetadataOnly) the file name and setup file stay those of the
            # content the app has, and what could not be told without the package is left out, so
            # Intune keeps what it has for it.
            $appBody = [ordered]@{
                '@odata.type'                  = '#microsoft.graph.win32LobApp'
                displayName                    = $displayName
                description                    = (Get-FirstValue $manifest.description $displayName)
                publisher                      = $publisher
            }
            if (-not $MetadataOnly) {
                $appBody.fileName      = [IO.Path]::GetFileName($Path)
                $appBody.setupFilePath = $setupFile
            }
            if ($installCmd)   { $appBody.installCommandLine   = $installCmd }
            if ($uninstallCmd) { $appBody.uninstallCommandLine = $uninstallCmd }
            $appBody.installExperience = @{
                runAsAccount          = (Get-FirstValue $manifest.runAsAccount 'system')
                deviceRestartBehavior = (Get-FirstValue $manifest.restartBehavior 'suppress')
            }
            # How long Intune lets the install run (its own default is 60 minutes), and whether the
            # Company Portal offers to uninstall it: each left as Intune has it unless app.json says
            if ($null -ne $manifest.maxRunTimeInMinutes) { $appBody.installExperience.maxRunTimeInMinutes = [int]"$($manifest.maxRunTimeInMinutes)" }
            if ($manifest.allowAvailableUninstall -is [bool]) { $appBody.allowAvailableUninstall = $manifest.allowAvailableUninstall }
            $appBody.allowedArchitectures           = ConvertTo-AllowedArchitecture (Get-FirstValue $manifest.architecture 'x64')
            $appBody.minimumSupportedWindowsRelease = $minOsRelease
            if ($detectionRule) { $appBody.detectionRules = @($detectionRule) }
            # Intune's own five, and whatever app.json adds or changes (Get-PackageReturnCode) — the
            # codes Test-IntuneWinApp judges a test install by as well
            $appBody.returnCodes = @(Get-PackageReturnCode -Manifest $manifest)
            if ($version) { $appBody.displayVersion = "$version" }
            Add-CommonAppProperty -Body $appBody -Manifest $manifest -ManifestDir $manifestDir

            # --- Requirement rules ---
            # A device that does not meet them reports the app as not applicable instead of trying
            # to install it. A WinGet package uses one to wait for winget to be ready.
            $requirementRules = @(foreach ($requirement in @($manifest.requirements)) {
                if (-not $requirement) { continue }
                if ("$($requirement.type)" -ne 'script') {
                    throw "Unknown requirement type '$($requirement.type)' in manifest (expected script)."
                }
                $scriptPath = "$($requirement.scriptFile)"
                if ($manifestDir -and -not [IO.Path]::IsPathRooted($scriptPath)) {
                    $scriptPath = Join-Path -Path $manifestDir -ChildPath $scriptPath
                }
                if (-not (Test-Path -LiteralPath $scriptPath)) { throw "Requirement script not found: $scriptPath" }
                [ordered]@{
                    '@odata.type'         = '#microsoft.graph.win32LobAppPowerShellScriptRequirement'
                    displayName           = (Get-FirstValue $requirement.displayName ([IO.Path]::GetFileName($scriptPath)))
                    enforceSignatureCheck = [bool]$requirement.enforceSignatureCheck
                    runAs32Bit            = [bool]$requirement.runAs32Bit
                    runAsAccount          = (Get-FirstValue $requirement.runAsAccount 'system')
                    scriptContent         = [Convert]::ToBase64String([IO.File]::ReadAllBytes($scriptPath))
                    detectionType         = (Get-FirstValue $requirement.detectionType 'boolean')
                    operator              = (Get-FirstValue $requirement.operator 'equal')
                    detectionValue        = (Get-FirstValue $requirement.detectionValue 'true')
                }
            })
            if ($requirementRules) { $appBody.requirementRules = $requirementRules }

            # --- What can be shown to be wrong ---------------------------------------------
            # The checks the studio's checklist makes (Get-PackageCheck), so a package published from
            # here stops where one published from the studio stops — a command running a file the
            # package does not hold, a detection rule that cannot match — and is warned about what
            # a folder copied from the previous release carries over. What the folder holds is only
            # judged when it is known for certain: -SourceFolder, which the build's output carries.
            $checks = @{ Version = "$version"; SetupFile = "$setupFile"; PackageProductCode = "$packageCode"; DetectionBase = "$manifestDir" }
            if ($SourceFolder) { $checks.Folder = $SourceFolder }
            if ($installCmd)   { $checks.InstallCommand = $installCmd }
            if ($uninstallCmd) { $checks.UninstallCommand = $uninstallCmd }
            if ($detectionRule) {
                # The rule as it goes out: an MSI rule with the product code it was given
                $checks.Detection = if ("$($detection.type)" -eq 'msi' -or -not $detection) { @{ type = 'msi'; productCode = $detectionRule.productCode } } else { $detection }
            }
            $setupVersion = if ($msiInfo) { $msiInfo.MsiProductVersion }
                            elseif ($SourceFolder -and (Get-SetupKind $setupFile) -eq 'exe') { (Get-SetupFileInfo -Path (Join-Path $SourceFolder $setupFile)).Version }
            if ($setupVersion) { $checks.SetupVersion = "$setupVersion" }
            $issues = @(Get-PackageCheck @checks)
            foreach ($issue in @($issues | Where-Object { $_.Severity -eq 'Warn' })) { Write-Warning $issue.Message }
            $blocking = @($issues | Where-Object { $_.Severity -eq 'Block' })
            if ($blocking) {
                throw ('Not published: ' + (($blocking | ForEach-Object { $_.Message.TrimEnd('.') + '.' }) -join ' ') + ' Nothing was created or changed.')
            }

            $tenant = (Get-MgContext).TenantId

            # --- Create or update? -----------------------------------------------------
            # app.json is the desired state. -Update makes running the same spec again
            # idempotent: create the app when it is missing, otherwise add a new content
            # version to the existing app and re-assert its metadata. Without -Update an
            # existing app is left alone and publishing stops, so nobody creates a
            # duplicate by re-running a publish.
            $record = Get-PublishedRecord -Manifest $manifest -Tenant $tenant
            $targetApp = Find-PublishTarget -DisplayName $displayName -ODataType 'win32LobApp' -TypeLabel 'a Win32 app' -Record $record
            $isUpdate = [bool]$targetApp
            $foundBy = Get-TargetSource -Target $targetApp -Record $record
            if ($MetadataOnly -and -not $isUpdate) {
                throw ("Intune has no Win32 app named '$displayName' to change. -MetadataOnly changes the settings of an app that is there; " +
                       'publish it with its content first, or pass -AppId to name the app. Nothing was created.')
            }
            $dependencies = @(Resolve-AppDependency -Manifest $manifest)

            # On an update, the settings it changes. Said before anything is changed, by whoever
            # has the plan: a package published on its own at once, a batch in its review.
            $current = $null
            $changes = @()
            if ($isUpdate) {
                $current = Get-IntuneAppState -Id $targetApp.id
                if ($current) { $changes = @(Compare-AppState -Sent $appBody -Held $current) }
            }

            $processAction = if ($MetadataOnly) {
                "Change the settings of Win32 app $($targetApp.id) in tenant $tenant (v$($targetApp.displayVersion) -> v$version; nothing is uploaded)"
            } elseif ($isUpdate) {
                "Update Win32 app $($targetApp.id) in tenant $tenant (v$($targetApp.displayVersion) -> v$version, new content version)"
            } else {
                "Create Win32 app in Intune tenant $tenant"
            }
            $processTarget = if ($Path) { "$displayName ($([IO.Path]::GetFileName($Path)))" } else { $displayName }

            [pscustomobject]@{
                PSTypeName    = 'Packwright.PublishPlan'
                Kind          = 'Win32'
                Action        = $(if ($MetadataOnly) { 'MetadataOnly' } elseif ($isUpdate) { 'Update' } else { 'Create' })
                SourceFolder  = $SourceFolder
                ManifestFile  = $manifestFile
                ManifestDir   = $manifestDir
                Manifest      = $manifest
                Path          = $Path
                Meta          = $meta
                DisplayName   = $displayName
                Version       = $version
                SetupFile     = $setupFile
                PackageCode   = $packageCode
                AppBody       = $appBody
                Target        = $targetApp
                FoundBy       = $foundBy
                IsUpdate      = $isUpdate
                MetadataOnly  = [bool]$MetadataOnly
                Current       = $current
                Changes       = @($changes)
                Record        = $record
                Tenant        = $tenant
                Dependencies  = $dependencies
                ProcessTarget = $processTarget
                ProcessAction = $processAction
            }
        }

        # The run: what a plan says, done. One package on its own is planned and run in one
        # call; a batch runs the plans its review approved, as they were when approved.
        function Invoke-PublishPlan {
            param($Plan)
            if ($Plan.Kind -eq 'Store') { return Invoke-StoreAppPlan -Plan $Plan }
            $Path         = $Plan.Path
            $MetadataOnly = $Plan.MetadataOnly
            $displayName  = $Plan.DisplayName
            $version      = $Plan.Version
            $meta         = $Plan.Meta
            $appBody      = $Plan.AppBody
            $targetApp    = $Plan.Target
            $isUpdate     = $Plan.IsUpdate
            $current      = $Plan.Current
            $dependencies = $Plan.Dependencies
            $manifestFile = $Plan.ManifestFile
            $record       = $Plan.Record
            $tenant       = $Plan.Tenant

            # Not $appId: PowerShell names are case-blind, so that would be the -AppId parameter, and
            # the next package down the pipeline would update this one's app instead of its own
            $publishedAppId = $null
            $cvId = $null
            if ($MetadataOnly) {
                # --- Settings only: the app keeps the content it has ------------------------
                $publishedAppId = $targetApp.id
                $cvId = Get-FirstValue $current.committedContentVersion $targetApp.committedContentVersion
                Write-Host "Changing the settings of Win32 app '$displayName' ($publishedAppId) — nothing is uploaded..."
                try {
                    Invoke-MgGraphRequest -Method PATCH -Uri "$graphBase/deviceAppManagement/mobileApps/$publishedAppId" `
                        -Body ($appBody | ConvertTo-Json -Depth 20) -ContentType 'application/json' -ErrorAction Stop | Out-Null
                }
                catch { if (Test-GraphForbidden $_) { throw (Get-GraphForbiddenMessage -Action "change '$displayName'") }; throw }
            }
            else {
                # --- 1. Create the app, or take over the existing one ----------------------
                if ($isUpdate) {
                    $publishedAppId = $targetApp.id
                    Write-Host "Updating Win32 app '$displayName' ($publishedAppId) — uploading a new content version..."
                }
                else {
                    Write-Host "Creating Win32 app '$displayName' in Intune..."
                    $app = $null; $createError = $null
                    try {
                        $app = Invoke-MgGraphRequest -Method POST -Uri "$graphBase/deviceAppManagement/mobileApps" `
                                   -Body ($appBody | ConvertTo-Json -Depth 20) -ContentType 'application/json' -ErrorAction Stop -ErrorVariable createError
                    }
                    catch { if (Test-GraphForbidden $_) { throw (Get-GraphForbiddenMessage -Action "create '$displayName'") }; throw }
                    $publishedAppId = $app.id
                    # No id means the POST reported an error instead of creating anything; going on
                    # would upload content to a nonexistent app and blame the user for the leftovers.
                    if ([string]::IsNullOrWhiteSpace($publishedAppId)) {
                        if (Test-GraphForbidden $createError) { throw (Get-GraphForbiddenMessage -Action "create '$displayName'") }
                        throw "Intune returned no app id for '$displayName' — the app was not created."
                    }
                    Write-Host "  App created: $publishedAppId"
                }

                $tempPayload = Join-Path -Path ([IO.Path]::GetTempPath()) -ChildPath ("IntunePackage_{0}.bin" -f [guid]::NewGuid())
                try {
                    # --- 2. Content version + file entry ---
                    $cv = Invoke-MgGraphRequest -Method POST -Uri "$graphBase/deviceAppManagement/mobileApps/$publishedAppId/microsoft.graph.win32LobApp/contentVersions" `
                              -Body '{}' -ContentType 'application/json'
                    $cvId = $cv.id

                    $payload  = Export-IntuneWinPayload -FilePath $Path -Destination $tempPayload
                    $fileBody = @{
                        '@odata.type' = '#microsoft.graph.mobileAppContentFile'
                        name          = [IO.Path]::GetFileName($Path)
                        size          = [int64]$meta.UnencryptedContentSize
                        sizeEncrypted = [int64]$payload.Length
                        manifest      = $null
                        isDependency  = $false
                    }
                    $contentFile = Invoke-MgGraphRequest -Method POST -Uri "$graphBase/deviceAppManagement/mobileApps/$publishedAppId/microsoft.graph.win32LobApp/contentVersions/$cvId/files" `
                                       -Body ($fileBody | ConvertTo-Json) -ContentType 'application/json'
                    $fileUri = "$graphBase/deviceAppManagement/mobileApps/$publishedAppId/microsoft.graph.win32LobApp/contentVersions/$cvId/files/$($contentFile.id)"

                    # --- 3. Upload payload to Azure Storage ---
                    $contentFile = Wait-IntuneFileState -Uri $fileUri -State 'azureStorageUriRequestSuccess'
                    Write-Host ("  Uploading content ({0:N1} MB)..." -f ($payload.Length / 1MB))
                    Send-IntuneAzureBlob -FilePath $tempPayload -SasUri $contentFile.azureStorageUri -FileUri $fileUri

                    # --- 4. Commit with encryption info from the package ---
                    $enc = $meta.EncryptionInfo
                    $commitBody = @{
                        fileEncryptionInfo = @{
                            encryptionKey        = $enc.EncryptionKey
                            macKey               = $enc.MacKey
                            initializationVector = $enc.InitializationVector
                            mac                  = $enc.Mac
                            profileIdentifier    = $enc.ProfileIdentifier
                            fileDigest           = $enc.FileDigest
                            fileDigestAlgorithm  = $enc.FileDigestAlgorithm
                        }
                    }
                    Invoke-MgGraphRequest -Method POST -Uri "$fileUri/commit" -Body ($commitBody | ConvertTo-Json -Depth 5) -ContentType 'application/json' | Out-Null
                    Wait-IntuneFileState -Uri $fileUri -State 'commitFileSuccess' | Out-Null

                    # --- 5. Point the app at the new content ----------------------------
                    # On an update the whole desired state rides along, so app.json stays the
                    # source of truth for metadata too. largeIcon is only part of the body when
                    # the manifest names an icon, so an existing icon is never wiped by accident,
                    # and assignments are not touched at all.
                    $patchBody = [ordered]@{}
                    if ($isUpdate) { foreach ($key in $appBody.Keys) { $patchBody[$key] = $appBody[$key] } }
                    else           { $patchBody['@odata.type'] = '#microsoft.graph.win32LobApp' }
                    $patchBody.committedContentVersion = "$cvId"
                    Invoke-MgGraphRequest -Method PATCH -Uri "$graphBase/deviceAppManagement/mobileApps/$publishedAppId" `
                        -Body ($patchBody | ConvertTo-Json -Depth 20) -ContentType 'application/json' | Out-Null
                }
                catch {
                    if ($isUpdate) {
                        # The app is only switched over in the final PATCH, so a failure here leaves
                        # it serving the previous content version — retrying is safe.
                        Write-Warning "App '$displayName' ($publishedAppId) still runs its previous content version; nothing was changed over. Safe to retry."
                    }
                    elseif ($publishedAppId) {
                        # Only send anyone hunting through the portal when there is really something there.
                        Write-Warning "App '$displayName' ($publishedAppId) was created but content upload did not complete — delete it in the portal before retrying."
                    }
                    if (Test-GraphForbidden $_) { throw (Get-GraphForbiddenMessage -Action "change '$displayName'") }
                    throw
                }
                finally {
                    if (Test-Path -LiteralPath $tempPayload) { Remove-Item -LiteralPath $tempPayload -Force -ErrorAction SilentlyContinue }
                }
            }

            # Last, once the app is complete: a dependency that cannot be set leaves a working
            # app that installs once its dependency is there, not a half-made one
            if ($dependencies) {
                try {
                    Set-AppDependency -TargetAppId $publishedAppId -Dependencies $dependencies
                    Write-Host ("  Depends on: " + (($dependencies | ForEach-Object { $_.Name }) -join ', '))
                }
                catch {
                    Write-Warning ("'$displayName' is published, but its dependency on $(($dependencies | ForEach-Object { $_.Name }) -join ', ') " +
                                   "could not be set: $($_.Exception.Message) Set it in the portal, or publish again with -Update.")
                }
            }

            Write-Host $(if ($MetadataOnly) {
                "  Done. '$displayName' has the settings from app.json and still runs content version $cvId; assignments were left as they were."
            } elseif ($isUpdate) {
                "  Done. '$displayName' now runs content version $cvId; assignments were left as they were."
            } else {
                "  Done. '$displayName' is published (no assignments yet)."
            }) -ForegroundColor Green

            # The app read back, against everything this run sent
            $sent = [ordered]@{}
            foreach ($key in $appBody.Keys) { $sent[$key] = $appBody[$key] }
            if (-not $MetadataOnly) { $sent.committedContentVersion = "$cvId" }
            $check = Confirm-AppState -Id $publishedAppId -Sent $sent
            Save-PublishedRecord -ManifestFile $manifestFile -Tenant $tenant -Id $publishedAppId -DisplayName $displayName -Current $record

            [pscustomobject]@{
                Action         = if ($MetadataOnly) { 'MetadataUpdated' } elseif ($isUpdate) { 'Updated' } else { 'Created' }
                AppId          = $publishedAppId
                DisplayName    = $displayName
                Version        = $version
                ContentVersion = "$cvId"
                TenantId       = $tenant
                PortalUrl      = "https://intune.microsoft.com/#view/Microsoft_Intune_Apps/SettingsMenu/~/0/appId/$publishedAppId"
                Verified       = $check.Verified
                Differences    = $check.Differences
            }
        }

        # --- Several packages: plan, review, run -----------------------------------------
        # Several package folders in one run are planned first - each one checked, built and
        # matched with its app in Intune, nothing changed there - and then reviewed one at a
        # time: what it will do, the settings it changes, what it warns about. Only then are the
        # approved ones published, one at a time and unattended, so whoever reviews is needed at
        # the start and not between the uploads. What was approved is what is published: the run
        # uploads the .intunewin that was reviewed, with the settings that were reviewed, and a
        # package whose app.json or .intunewin has changed since is left for another review. A
        # failure stops its own package; one that would stop every package the same way - the
        # sign-in, a 403 - stops the rest. A batch file in Output\Batches keeps the decisions and
        # what became of each package, and -Batch publishes what it approved and is not published
        # yet: after a failure, or tonight.

        # Where the studio keeps package folders (Settings, PackageRoot): a bare name given to
        # -SourceFolder is looked for there first, so VLC* finds the VLC package from anywhere
        function Get-PackageRoot {
            $saved = $null
            try {
                $settings = Get-Content -LiteralPath (Join-Path $env:APPDATA 'Packwright\settings.json') -Raw -ErrorAction Stop | ConvertFrom-Json
                $saved = "$($settings.PackageRoot)".Trim()
            }
            catch { }
            if ($saved) { $saved } else { Join-Path $env:USERPROFILE 'IntunePackages' }
        }

        # The package folders -SourceFolder names. A folder that is there is taken as written;
        # anything else may be a wildcard, and a bare name is looked for in the package root
        # first and then here. A name that finds nothing stops the run before anything is built.
        function Resolve-PackageFolder {
            param([string[]]$Value)
            $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($item in @($Value | Where-Object { "$_".Trim() })) {
                $found = @()
                if (Test-Path -LiteralPath $item) {
                    if (-not (Test-Path -LiteralPath $item -PathType Container)) {
                        throw "-SourceFolder takes package folders, and $item is a file. Nothing was published."
                    }
                    $found = @((Resolve-Path -LiteralPath $item).ProviderPath)
                }
                else {
                    $bare = -not [IO.Path]::IsPathRooted($item) -and $item -notmatch '[\\/]'
                    $places = if ($bare) { @((Get-PackageRoot), (Get-Location).ProviderPath) } else { @('') }
                    foreach ($place in $places) {
                        $pattern = if ($place) { Join-Path -Path $place -ChildPath $item } else { $item }
                        $found = @(Resolve-Path -Path $pattern -ErrorAction SilentlyContinue |
                                   Where-Object { Test-Path -LiteralPath $_.ProviderPath -PathType Container } |
                                   ForEach-Object { $_.ProviderPath })
                        if ($found) { break }
                    }
                    if (-not $found) {
                        throw ("No package folder matches '$item'" + $(if ($bare) { " (looked for in $($places -join ' and '))" } else { '' }) +
                               '. Nothing was published.')
                    }
                }
                foreach ($folder in $found) { if ($seen.Add($folder)) { $folder } }
            }
        }

        function Get-FileSha256 {
            param([string]$File)
            if ($File -and (Test-Path -LiteralPath $File -PathType Leaf)) { (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash }
        }

        # One line of something long, for a table or a summary
        function Get-ShortText {
            param([string]$Text, [int]$Length = 110)
            $line = ($Text -replace '\s*\r?\n\s*', ' ').Trim()
            if ($line.Length -le $Length) { return $line }
            $line.Substring(0, $Length - 3) + '...'
        }

        # Every app of one type in Intune - to find the one a package was published as and that
        # has been renamed in the portal since, which a lookup by its name no longer finds
        function Get-IntuneAppList {
            param([string]$ODataType)
            $uri = "$graphBase/deviceAppManagement/mobileApps?`$filter=" + [Uri]::EscapeDataString("isof('microsoft.graph.$ODataType')") +
                   '&$select=id,displayName,displayVersion'
            $apps = [System.Collections.Generic.List[object]]::new()
            while ($uri) {
                $page = Invoke-MgGraphRequest -Method GET -Uri $uri -ErrorAction Stop
                foreach ($app in @($page.value)) { if ($app) { $apps.Add($app) } }
                $uri = $page.'@odata.nextLink'
            }
            $apps.ToArray()
        }

        # Apps whose name holds this package's name, or is held in it: "Autopilot - Mapped drives"
        # for "Mapped drives". The closest in length first, three at most.
        function Find-SimilarApp {
            param([string]$DisplayName, [object[]]$Apps)
            $wanted = ($DisplayName -replace '\s+', ' ').Trim().ToLowerInvariant()
            if ($wanted.Length -lt 4) { return }
            @($Apps | Where-Object {
                $held = ("$($_.displayName)" -replace '\s+', ' ').Trim().ToLowerInvariant()
                $held.Length -ge 4 -and $held -ne $wanted -and ($held.Contains($wanted) -or $wanted.Contains($held))
            } | Sort-Object { [Math]::Abs("$($_.displayName)".Length - $DisplayName.Length) } | Select-Object -First 3)
        }

        # A package the batch would create while Intune has an app of a similar name: the review
        # offers to update that app instead. Intune's apps are listed once per batch and type, in
        # -Cache. Not with -AllowDuplicateName, which asks for a new app.
        function Set-BatchSimilar {
            param($Entry, [hashtable]$Cache)
            $Entry.Similar = @()
            if ($null -eq $Cache -or -not $Entry.Plan -or $Entry.Plan.Target -or $AllowDuplicateName) { return }
            $type = if ($Entry.Plan.Kind -eq 'Store') { 'winGetApp' } else { 'win32LobApp' }
            if (-not $Cache.ContainsKey($type)) {
                $Cache[$type] = try { @(Get-IntuneAppList -ODataType $type) }
                                catch { Write-Warning "Intune's apps could not be listed to look for a similar name: $($_.Exception.Message)"; @() }
            }
            $Entry.Similar = @(Find-SimilarApp -DisplayName $Entry.Plan.DisplayName -Apps $Cache[$type])
        }

        # One package of a batch, planned. What the plan says along the way is kept instead of
        # printed: its warnings are part of what is reviewed, and the rest is what a package
        # published on its own says as it goes. One that cannot be published is an entry with
        # the reason. -Path plans an .intunewin already built; -TargetAppId names the app.
        function New-BatchEntry {
            param([string]$Folder, [string]$Path, [string]$TargetAppId, [hashtable]$SimilarCache)
            $captured = @(& {
                try { Get-PublishPlan -Path $Path -SourceFolder $Folder -TargetAppId $TargetAppId -QuietBuild }
                catch { [pscustomobject]@{ PSTypeName = 'Packwright.PlanError'; Message = $_.Exception.Message } }
            } 3>&1 6>&1)
            $plan    = $captured | Where-Object { $_.PSObject.TypeNames -contains 'Packwright.PublishPlan' } | Select-Object -Last 1
            $failure = $captured | Where-Object { $_.PSObject.TypeNames -contains 'Packwright.PlanError' } | Select-Object -Last 1
            $entry = [pscustomobject]@{
                Folder         = $Folder
                Name           = $(if ($plan) { (@($plan.DisplayName, $plan.Version) | Where-Object { "$_".Trim() }) -join ' ' } else { Split-Path -Leaf $Folder })
                Plan           = $plan
                Blocked        = $(if ($plan) { '' } elseif ($failure) { $failure.Message } else { 'It could not be planned.' })
                Warnings       = @($captured | Where-Object { $_ -is [System.Management.Automation.WarningRecord] } | ForEach-Object { $_.Message })
                Similar        = @()
                ChosenAppId    = $TargetAppId
                PackageSha256  = $(if ($plan) { Get-FileSha256 -File $plan.Path })
                ManifestSha256 = $(if ($plan) { Get-FileSha256 -File $plan.ManifestFile })
                Decision       = $(if ($plan) { '' } else { 'blocked' })
                Status         = ''
                Message        = ''
                Result         = $null
                PublishedAt    = ''
            }
            Set-BatchSimilar -Entry $entry -Cache $SimilarCache
            $entry
        }

        # A package planned again in the review - after the studio, or for another app - keeps
        # its place in the batch and takes on the new plan
        function Update-BatchEntry {
            param($Entry, $From)
            foreach ($name in 'Name', 'Plan', 'Blocked', 'Warnings', 'Similar', 'ChosenAppId', 'PackageSha256', 'ManifestSha256') { $Entry.$name = $From.$name }
            $Entry.Decision = ''
        }

        # What a batch file keeps of a package: what was decided, about what, and what became of it
        function Format-BatchChange {
            param($Plan)
            if (-not $Plan) { return }
            foreach ($change in @($Plan.Changes)) { "$($change.Property): $($change.Intune) -> $($change.Sent)" }
        }

        function ConvertTo-BatchRecord {
            param($Entry)
            $plan = $Entry.Plan
            [ordered]@{
                folder         = $Entry.Folder
                name           = $Entry.Name
                decision       = $Entry.Decision
                action         = $(if ($plan) { $plan.Action })
                appId          = $(if ($plan -and $plan.Target) { "$($plan.Target.id)" })
                chosenAppId    = $(if ($Entry.ChosenAppId) { $Entry.ChosenAppId })
                package        = $(if ($plan) { $plan.Path })
                packageSha256  = $Entry.PackageSha256
                manifest       = $(if ($plan) { $plan.ManifestFile })
                manifestSha256 = $Entry.ManifestSha256
                changes        = @(Format-BatchChange -Plan $plan)
                warnings       = @($Entry.Warnings)
                reason         = $(if ($Entry.Blocked) { $Entry.Blocked })
                status         = $Entry.Status
                message        = $Entry.Message
                result         = $(if ($Entry.Result) {
                                     [ordered]@{ action = $Entry.Result.Action; appId = $Entry.Result.AppId; contentVersion = $Entry.Result.ContentVersion
                                                 portalUrl = $Entry.Result.PortalUrl; at = $Entry.PublishedAt }
                                 })
            }
        }

        function New-BatchDocument {
            param([object[]]$Entries, [datetime]$Planned)
            $context = Get-MgContext
            [ordered]@{
                packwright         = 'batch'
                planned            = $Planned.ToString('s')
                tenant             = "$($context.TenantId)"
                account            = "$(Get-FirstValue $context.Account $context.ClientId)"
                update             = [bool]$Update
                metadataOnly       = [bool]$MetadataOnly
                allowDuplicateName = [bool]$AllowDuplicateName
                packages           = @($Entries | ForEach-Object { ConvertTo-BatchRecord -Entry $_ })
            }
        }

        function Save-BatchFile {
            param([string]$File, $Document)
            try {
                $null = New-Item -ItemType Directory -Path (Split-Path -Parent $File) -Force
                ($Document | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $File -Encoding UTF8
            }
            catch { Write-Warning "The batch file $File could not be written: $($_.Exception.Message) What was approved is not kept for -Batch." }
        }

        # This script as the person running it would type it
        function Get-SelfCommand {
            if ((Get-Location).ProviderPath -eq $PSScriptRoot) { '.\Publish-IntuneWinApp.ps1' }
            else { "& '$(Join-Path $PSScriptRoot 'Publish-IntuneWinApp.ps1')'" }
        }

        # --- What a review shows -----------------------------------------------------------
        function Write-CardLine {
            param([string]$Label, [string[]]$Text, [string]$Color)
            $first = $true
            foreach ($line in $Text) {
                $prefix = if ($first) { '  {0,-10} ' -f $Label } else { ' ' * 13 }
                if ($Color) { Write-Host ($prefix + $line) -ForegroundColor $Color } else { Write-Host ($prefix + $line) }
                $first = $false
            }
        }

        function Get-BatchInstallText {
            param($Plan)
            $runAs = if ($Plan.Kind -eq 'Store') { "$($Plan.RunAs)" } else { "$($Plan.AppBody.installExperience.runAsAccount)" }
            $who = if ($runAs -eq 'user') { 'the signed-in user' } else { 'SYSTEM' }
            $winget = $Plan.Manifest.winget
            if ($winget -and "$($winget.id)".Trim()) {
                $from = if ("$($winget.source)" -eq 'msstore') { 'the Microsoft Store' } else { 'the WinGet community repository' }
                $what = if ("$($winget.version)".Trim()) { "$($winget.id) $($winget.version)" } else { "$($winget.id), the newest version" }
                return ((@("$what from $from", "$($winget.architecture)".Trim(), "as $who") | Where-Object { $_ }) -join ', ')
            }
            "$(Get-ShortText "$($Plan.AppBody.installCommandLine)" 90), as $who"
        }

        function Get-BatchDetectionText {
            param($Plan)
            if ($Plan.Kind -eq 'Store') { return 'Intune detects the app itself, and keeps it up to date.' }
            $detection = $Plan.Manifest.detection
            if ($detection) {
                $rule = if ("$($detection.type)" -eq 'msi') { @{ type = 'msi'; productCode = (Get-FirstValue $detection.productCode $Plan.PackageCode) } } else { $detection }
                return (Test-DetectionRule -Detection $rule -BaseFolder $Plan.ManifestDir -PackageProductCode $Plan.PackageCode).Message
            }
            $code = @($Plan.AppBody.detectionRules | Where-Object { $_ })[0].productCode
            if ($code) { return "Intune checks that the MSI product $code is installed." }
            'app.json names none, and the app keeps the rule it has.'
        }

        function Write-BatchCard {
            param($Entry, [int]$Number, [int]$Count)
            $plan = $Entry.Plan
            Write-Host ''
            Write-Host ("--- $Number of $Count ").PadRight(78, '-') -ForegroundColor Cyan
            Write-Host $Entry.Name
            Write-Host $Entry.Folder -ForegroundColor DarkGray
            Write-Host ''
            if (-not $plan) {
                Write-CardLine 'Blocked' $Entry.Blocked 'Red'
                Write-Host ''
                return
            }
            $target = $plan.Target
            if (-not $target -and $Entry.Similar) {
                Write-CardLine 'Intune' @("Creates a new app: no app is called '$($plan.DisplayName)', and app.json remembers none.",
                                          'Apps in Intune with a similar name:') 'Yellow'
                $number = 0
                foreach ($app in $Entry.Similar) {
                    $number++
                    Write-CardLine '' ("  $number  $($app.id)  '$($app.displayName)'" + $(if ($app.displayVersion) { "  v$($app.displayVersion)" } else { '' })) 'Yellow'
                }
            }
            elseif (-not $target) { Write-CardLine 'Intune' "Creates a new app, '$($plan.DisplayName)'." }
            else {
                $how = switch ($plan.FoundBy) { 'Record' { 'the app this folder was published as' } 'AppId' { 'the app chosen in this review' } default { 'found by its name' } }
                $what = if ($plan.Action -eq 'MetadataOnly') { 'Changes the settings of' } else { 'Updates' }
                Write-CardLine 'Intune' @("$what '$($target.displayName)' ($($target.id)), $how.",
                                          $(if ($plan.Action -eq 'MetadataOnly') { 'Nothing is uploaded, and assignments are kept.' } else { 'Assignments are kept.' }))
            }
            $content = if ($plan.Kind -eq 'Store') { 'Nothing to upload: Intune gets the app from the Microsoft Store.' }
                       elseif ($plan.MetadataOnly) { 'Nothing is uploaded; the app keeps the content it has.' }
                       else { '{0}, {1:N2} MB, SHA-256 {2}' -f (Split-Path -Leaf $plan.Path), ((Get-Item -LiteralPath $plan.Path).Length / 1MB), (Get-ShortText "$($Entry.PackageSha256)" 19) }
            Write-CardLine 'Content' $content
            Write-CardLine 'Installs' (Get-BatchInstallText -Plan $plan)
            Write-CardLine 'Detection' (Get-BatchDetectionText -Plan $plan)
            $requirements = @($plan.AppBody.requirementRules | ForEach-Object { $_.displayName } | Where-Object { $_ })
            if ($requirements) { Write-CardLine 'Requires' ($requirements -join ', ') }
            if (-not $target) { Write-CardLine 'Settings' 'A new app gets every setting app.json gives.' }
            elseif (-not $plan.Current) { Write-CardLine 'Settings' 'The app could not be read, so the settings this changes are not known.' 'Yellow' }
            elseif (-not $plan.Changes) {
                Write-CardLine 'Settings' $(if ($plan.Kind -eq 'Win32' -and -not $plan.MetadataOnly) { 'Intune already has every setting app.json gives; the content is what is new.' }
                                            else { 'Intune already has every setting app.json gives.' })
            }
            else {
                Write-CardLine 'Settings' (@('Settings this changes in Intune (now -> app.json):') + @(Format-BatchChange -Plan $plan | ForEach-Object { "  $_" }))
            }
            if ($Entry.Warnings) { Write-CardLine 'Warnings' $Entry.Warnings 'Yellow' } else { Write-CardLine 'Warnings' 'None.' }
            Write-Host ''
        }

        # The batch at a glance, after planning: what each package would do in Intune
        function Write-BatchTable {
            param([object[]]$Entries)
            $rows = @(foreach ($entry in $Entries) {
                $plan = $entry.Plan
                $intune = if (-not $plan) { '-' }
                          elseif (-not $plan.Target) { 'create' }
                          else {
                              $how = switch ($plan.FoundBy) { 'Record' { 'remembered' } 'AppId' { 'chosen' } default { 'by name' } }
                              "$(if ($plan.Action -eq 'MetadataOnly') { 'settings' } else { 'update' }), $how"
                          }
                $changes = if (-not $plan) { '-' }
                           elseif (-not $plan.Target) { 'new app' }
                           else {
                               $parts = @()
                               if ($plan.Kind -eq 'Win32' -and -not $plan.MetadataOnly) { $parts += 'content' }
                               if (-not $plan.Current) { $parts += 'settings unknown' }
                               elseif ($plan.Changes.Count) { $parts += "$($plan.Changes.Count) setting$(if ($plan.Changes.Count -ne 1) { 's' })" }
                               if ($parts) { $parts -join ', ' } else { 'nothing' }
                           }
                $checks = if (-not $plan) { 'blocked' }
                          else {
                              $notes = @(if ($entry.Warnings) { "$($entry.Warnings.Count) warning$(if ($entry.Warnings.Count -ne 1) { 's' })" }
                                         if ($entry.Similar) { 'similar name' })
                              if ($notes) { $notes -join ', ' } else { 'ok' }
                          }
                [pscustomobject]@{
                    Name    = $entry.Name; Intune = $intune; Changes = $changes; Checks = $checks
                    Color   = $(if (-not $plan) { 'Red' } elseif ($checks -ne 'ok') { 'Yellow' } else { '' })
                }
            })
            $widths = foreach ($column in 'Name', 'Intune', 'Changes') {
                [Math]::Min(44, [Math]::Max(7, ($rows | ForEach-Object { "$($_.$column)".Length } | Measure-Object -Maximum).Maximum))
            }
            $format = "  {0,-$($widths[0])}  {1,-$($widths[1])}  {2,-$($widths[2])}  {3}"
            Write-Host ($format -f 'Package', 'Intune', 'Changes', 'Checks') -ForegroundColor DarkGray
            foreach ($row in $rows) {
                $line = $format -f (Get-ShortText $row.Name $widths[0]), $row.Intune, $row.Changes, $row.Checks
                if ($row.Color) { Write-Host $line -ForegroundColor $row.Color } else { Write-Host $line }
            }
            foreach ($entry in @($Entries | Where-Object { -not $_.Plan })) {
                Write-Host ''
                Write-Host "  $($entry.Name): $($entry.Blocked)" -ForegroundColor Red
            }
        }

        # One choice in the review, asked through Read-PublishChoice. A PowerShell that cannot
        # ask - one started -NonInteractive, a scheduled task - is told how to do without.
        function Read-BatchChoice {
            param([string]$Message, [string[]]$Choices)
            try { Read-PublishChoice -Caption '' -Message $Message -Choices $Choices -Default -1 }
            catch [System.Management.Automation.PipelineStoppedException] { throw }
            catch {
                throw ("A batch is reviewed one package at a time, and this PowerShell cannot ask: $($_.Exception.Message) " +
                       'Review it from a console window, or pass -Confirm:$false to publish every package that can be published, ' +
                       'without a review. Nothing was published.')
            }
        }

        # Package by package: the card, and a choice - approve it, skip it, update an app of a
        # similar name instead of creating one, or open it in the studio to change it, after
        # which it is planned again and shown again. Quitting leaves the rest unreviewed.
        function Invoke-BatchReview {
            param([object[]]$Entries, [hashtable]$SimilarCache)
            $studio = Join-Path $PSScriptRoot 'Packwright.ps1'
            $canOpenStudio = (Test-Path -LiteralPath $studio) -and [Environment]::UserInteractive
            for ($i = 0; $i -lt $Entries.Count; $i++) {
                $entry = $Entries[$i]
                while (-not $entry.Decision) {
                    Write-BatchCard -Entry $entry -Number ($i + 1) -Count $Entries.Count
                    $choices = [System.Collections.Generic.List[object]]::new()
                    if ($entry.Plan) {
                        $choices.Add(@{ Label = $(if (-not $entry.Plan.Target -and $entry.Similar) { '&Create a new app' } else { '&Approve' }); Do = 'approve' })
                        $number = 0
                        foreach ($app in $entry.Similar) { $number++; $choices.Add(@{ Label = "&$number Update $($app.id) instead"; Do = "app:$($app.id)" }) }
                    }
                    $choices.Add(@{ Label = '&Skip'; Do = 'skip' })
                    if ($canOpenStudio) { $choices.Add(@{ Label = '&Open in the studio'; Do = 'studio' }) }
                    $choices.Add(@{ Label = '&Quit the review'; Do = 'quit' })
                    $message = if ($entry.Plan) { 'Publish this package?' } else { 'This package cannot be published as it is.' }
                    $answer = $choices[(Read-BatchChoice -Message $message -Choices @($choices | ForEach-Object { $_.Label }))].Do
                    switch -Wildcard ($answer) {
                        'approve' { $entry.Decision = 'approved' }
                        'skip'    { $entry.Decision = $(if ($entry.Plan) { 'skipped' } else { 'blocked' }) }
                        'quit'    {
                            foreach ($rest in $Entries) { if (-not $rest.Decision) { $rest.Decision = $(if ($rest.Plan) { 'not reviewed' } else { 'blocked' }) } }
                            return
                        }
                        'studio'  {
                            Write-Host "Opening $($entry.Folder) in the studio. Close the studio to come back here: the package is then planned again." -ForegroundColor Cyan
                            Start-Process -FilePath (Get-Process -Id $PID).Path -Wait `
                                -ArgumentList ('-NoProfile -STA -File "{0}" -SourceFolder "{1}"' -f $studio, $entry.Folder)
                            Update-BatchEntry -Entry $entry -From (New-BatchEntry -Folder $entry.Folder -SimilarCache $SimilarCache)
                        }
                        'app:*'   {
                            $chosen = $answer.Substring(4)
                            Update-BatchEntry -Entry $entry -From (New-BatchEntry -Folder $entry.Folder -Path "$($entry.Plan.Path)" -TargetAppId $chosen -SimilarCache $SimilarCache)
                        }
                    }
                }
            }
        }

        # --- Running what was approved -------------------------------------------------------
        # The files a package was approved with, still the same: the .intunewin that was reviewed
        # (another build has another hash, its encryption keys being new each time) and app.json
        function Get-BatchDrift {
            param([string]$Package, [string]$PackageSha256, [string]$Manifest, [string]$ManifestSha256)
            if ($Package -and -not (Test-Path -LiteralPath $Package -PathType Leaf)) {
                return "The .intunewin that was approved, $Package, is not there any more."
            }
            if ($Package -and (Get-FileSha256 -File $Package) -ne $PackageSha256) {
                return "$(Split-Path -Leaf $Package) is not the one that was approved: it was built again, or changed, since."
            }
            if ($Manifest -and -not (Test-Path -LiteralPath $Manifest -PathType Leaf)) {
                return "The app.json that was approved, $Manifest, is not there any more."
            }
            if ($Manifest -and (Get-FileSha256 -File $Manifest) -ne $ManifestSha256) {
                return 'app.json was changed after the package was approved.'
            }
        }

        # A failure that would fail every package the same way, so the rest are not tried
        function Test-BatchStop {
            param($ErrorRecord)
            (Test-GraphForbidden $ErrorRecord) -or "$ErrorRecord" -match 'Authentication needed|Not connected to Microsoft Graph|\b401\b|Unauthorized'
        }

        # One approved package published, as a package on its own is - its messages as they come -
        # with any error taken as this package's failure rather than the end of the batch
        function Invoke-BatchPublish {
            param($Plan)
            try {
                $output = @(& { $ErrorActionPreference = 'Stop'; Invoke-PublishPlan -Plan $Plan })
                [pscustomobject]@{
                    Status = 'published'; Message = ''; Stop = $false
                    Result = ($output | Where-Object { $_ -and $_.PSObject.Properties['AppId'] } | Select-Object -Last 1)
                }
            }
            catch {
                Write-Host "  Failed: $($_.Exception.Message)" -ForegroundColor Red
                [pscustomobject]@{ Status = 'failed'; Message = $_.Exception.Message; Result = $null; Stop = [bool](Test-BatchStop $_) }
            }
        }

        function Invoke-BatchRun {
            param([object[]]$Entries, [object[]]$AllEntries, [string]$BatchFile, [datetime]$Planned)
            $stopped = ''
            for ($i = 0; $i -lt $Entries.Count; $i++) {
                $entry = $Entries[$i]
                Write-Host ''
                Write-Host ('[{0}/{1}] {2}' -f ($i + 1), $Entries.Count, $entry.Name) -ForegroundColor Cyan
                $drift = Get-BatchDrift -Package "$($entry.Plan.Path)" -PackageSha256 "$($entry.PackageSha256)" `
                             -Manifest "$($entry.Plan.ManifestFile)" -ManifestSha256 "$($entry.ManifestSha256)"
                if ($stopped) {
                    $entry.Status = 'not run'
                    $entry.Message = $stopped
                    Write-Host "  Not run: $stopped" -ForegroundColor Yellow
                }
                elseif ($drift) {
                    $entry.Status = 'changed'
                    $entry.Message = "$drift It was not published; plan and review it again."
                    Write-Host "  $($entry.Message)" -ForegroundColor Yellow
                }
                else {
                    $outcome = Invoke-BatchPublish -Plan $entry.Plan
                    $entry.Status = $outcome.Status
                    $entry.Message = $outcome.Message
                    $entry.Result = $outcome.Result
                    if ($outcome.Result) { $entry.PublishedAt = (Get-Date).ToString('s'); $outcome.Result }
                    if ($outcome.Stop) { $stopped = "$($entry.Name) failed on the sign-in or on permissions, which would stop every package the same way." }
                }
                Save-BatchFile -File $BatchFile -Document (New-BatchDocument -Entries $AllEntries -Planned $Planned)
            }
        }

        function Get-BatchOutcome {
            param($Record)
            $result = $Record.result
            switch ("$($Record.status)") {
                'published' {
                    $what = switch ("$($result.action)") { 'Created' { 'created' } 'MetadataUpdated' { 'settings changed' } default { 'updated' } }
                    return [pscustomobject]@{
                        Text  = "Published: $what, app $($result.appId)" + $(if ("$($result.contentVersion)") { ", content version $($result.contentVersion)" } else { '' })
                        Color = 'Green'
                    }
                }
                'failed'  { return [pscustomobject]@{ Text = "Failed: $(Get-ShortText "$($Record.message)")"; Color = 'Red' } }
                'changed' { return [pscustomobject]@{ Text = "Not published: $(Get-ShortText "$($Record.message)")"; Color = 'Yellow' } }
                'not run' { return [pscustomobject]@{ Text = 'Not run: an earlier package failed on the sign-in or on permissions'; Color = 'Yellow' } }
                'pending' { return [pscustomobject]@{ Text = 'Approved, not published yet'; Color = 'Yellow' } }
            }
            switch ("$($Record.decision)") {
                'blocked'      { [pscustomobject]@{ Text = "Blocked: $(Get-ShortText "$($Record.reason)")"; Color = 'Red' } }
                'skipped'      { [pscustomobject]@{ Text = 'Skipped in the review'; Color = 'DarkGray' } }
                'not reviewed' { [pscustomobject]@{ Text = 'Not reviewed'; Color = 'DarkGray' } }
                default        { [pscustomobject]@{ Text = "$($Record.decision)"; Color = 'Gray' } }
            }
        }

        function Write-BatchSummary {
            param([object[]]$Records, [string]$BatchFile, [datetime]$Started)
            $took = (Get-Date) - $Started
            $counts = [ordered]@{
                'published'              = @($Records | Where-Object { "$($_.status)" -eq 'published' }).Count
                'failed'                 = @($Records | Where-Object { "$($_.status)" -eq 'failed' }).Count
                'changed since approved' = @($Records | Where-Object { "$($_.status)" -eq 'changed' }).Count
                'not run'                = @($Records | Where-Object { "$($_.status)" -eq 'not run' }).Count
                'not published yet'      = @($Records | Where-Object { "$($_.status)" -eq 'pending' }).Count
                'skipped'                = @($Records | Where-Object { "$($_.decision)" -in 'skipped', 'not reviewed' }).Count
                'blocked'                = @($Records | Where-Object { "$($_.decision)" -eq 'blocked' }).Count
            }
            $said = @($counts.GetEnumerator() | Where-Object { $_.Value } | ForEach-Object { "$($_.Value) $($_.Key)" })
            Write-Host ''
            Write-Host ('Batch finished in {0} min {1} s: {2}.' -f [int][Math]::Floor($took.TotalMinutes), $took.Seconds, ($said -join ', ')) -ForegroundColor Cyan
            $width = [Math]::Min(44, [Math]::Max(7, ($Records | ForEach-Object { "$($_.name)".Length } | Measure-Object -Maximum).Maximum))
            foreach ($record in $Records) {
                $outcome = Get-BatchOutcome -Record $record
                Write-Host ("  {0,-$width}  {1}" -f (Get-ShortText "$($record.name)" $width), $outcome.Text) -ForegroundColor $outcome.Color
            }
            Write-Host ''
            Write-Host "Batch file: $BatchFile"
            if (@($Records | Where-Object { "$($_.decision)" -eq 'approved' -and "$($_.status)" -in 'failed', 'not run', 'pending' }).Count) {
                Write-Host 'To publish what was approved and is not published yet:'
                Write-Host "  $(Get-SelfCommand) -Batch '$BatchFile'"
            }
        }

        # Several folders: planned, the plans at a glance, reviewed, and the approved ones run
        function Invoke-PublishBatch {
            param([string[]]$Folders)
            $planned = Get-Date
            $similarCache = @{}
            Write-Host ''
            Write-Host "Planning $($Folders.Count) packages. Each is checked and built; nothing is changed in Intune yet." -ForegroundColor Cyan
            $entries = @(for ($i = 0; $i -lt $Folders.Count; $i++) {
                Write-Host ('  {0}/{1}  {2}' -f ($i + 1), $Folders.Count, (Split-Path -Leaf $Folders[$i]))
                New-BatchEntry -Folder $Folders[$i] -SimilarCache $similarCache
            })
            Write-Host ''
            Write-BatchTable -Entries $entries
            $reviewable = @($entries | Where-Object { $_.Plan })
            if ($WhatIfPreference) {
                for ($i = 0; $i -lt $reviewable.Count; $i++) { Write-BatchCard -Entry $reviewable[$i] -Number ($i + 1) -Count $reviewable.Count }
                Write-Host 'What if: this is the plan. Nothing was published, and nothing was changed in Intune.'
                return
            }
            if (-not $reviewable) {
                Write-Host ''
                Write-Host 'None of these packages can be published. Nothing was changed in Intune.' -ForegroundColor Red
                return
            }
            $batchFile = Join-Path $PSScriptRoot ('Output\Batches\Batch {0:yyyy-MM-dd HHmmss}.json' -f $planned)
            if ($batchNoReview) { foreach ($entry in $reviewable) { $entry.Decision = 'approved' } }
            else {
                Write-Host ''
                Write-Host "$($reviewable.Count) to review, one at a time. Nothing has been changed in Intune." -ForegroundColor Cyan
                Invoke-BatchReview -Entries $reviewable -SimilarCache $similarCache
            }
            $approved = @($reviewable | Where-Object { $_.Decision -eq 'approved' })
            foreach ($entry in $approved) { $entry.Status = 'pending' }
            Save-BatchFile -File $batchFile -Document (New-BatchDocument -Entries $entries -Planned $planned)
            if (-not $batchNoReview) {
                $notApproved = @($reviewable | Where-Object { $_.Decision -in 'skipped', 'not reviewed' }).Count
                Write-Host ''
                Write-Host ('Review finished: {0} approved{1}.' -f $approved.Count, $(if ($notApproved) { ", $notApproved skipped" } else { '' })) -ForegroundColor Cyan
            }
            if (-not $approved) {
                Write-Host "Nothing was approved, so nothing is published. The review is kept in $batchFile."
                return
            }
            if (-not $batchNoReview) {
                $now = Read-BatchChoice -Message ('Publish the {0} approved package{1} now, one at a time?' -f $approved.Count, $(if ($approved.Count -ne 1) { 's' } else { '' })) `
                           -Choices '&Yes', '&No, later'
                if ($now -ne 0) {
                    Write-Host 'Nothing was published. To publish what was approved - later, or once someone else has read the batch file:'
                    Write-Host "  $(Get-SelfCommand) -Batch '$batchFile'"
                    return
                }
            }
            Invoke-BatchRun -Entries $approved -AllEntries $entries -BatchFile $batchFile -Planned $planned
            Write-BatchSummary -Records @((New-BatchDocument -Entries $entries -Planned $planned).packages) -BatchFile $batchFile -Started $planned
        }

        # What a package's plan says now, held against what was approved: the same action, the
        # same app and the same settings changed - or what differs, in words
        function Compare-BatchPlan {
            param($Package, $Plan)
            $words = @{ Create = 'create a new app'; Update = 'update'; MetadataOnly = 'change the settings only' }
            $approvedApp = "$($Package.appId)"
            $nowApp = if ($Plan.Target) { "$($Plan.Target.id)" } else { '' }
            @(
                if ("$($Plan.Action)" -ne "$($Package.action)") { "it would $($words["$($Plan.Action)"]) instead of $($words["$($Package.action)"])" }
                elseif ($nowApp -ne $approvedApp) { "it would go to app $(Get-FirstValue $nowApp 'a new one') instead of $(Get-FirstValue $approvedApp 'a new one')" }
                if ((@(Format-BatchChange -Plan $Plan) -join "`n") -ne (@($Package.changes) -join "`n")) { 'the settings it changes are not the ones that were approved' }
            ) -join '; '
        }

        # -Batch: what a batch file approved and is not published yet, each package first held
        # against what was approved - its files, and what it would do in Intune - and published
        # only if that is all the same. With the switches the batch was planned with.
        function Invoke-SavedBatch {
            param([string]$BatchFile)
            if (-not (Test-Path -LiteralPath $BatchFile -PathType Leaf)) { throw "There is no batch file $BatchFile. Nothing was published." }
            $file = (Resolve-Path -LiteralPath $BatchFile).ProviderPath
            $saved = $null
            try { $saved = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable } catch { }
            if ("$($saved.packwright)" -ne 'batch' -or $saved.packages -isnot [System.Collections.IList]) {
                throw "$file is not a batch file Packwright wrote. Nothing was published."
            }
            $tenant = "$((Get-MgContext).TenantId)"
            if ("$($saved.tenant)" -and "$($saved.tenant)" -ne $tenant) {
                throw "The batch was planned in tenant $($saved.tenant), and this sign-in is to tenant $tenant. Nothing was published."
            }
            $Update             = [bool]$saved.update
            $MetadataOnly       = [bool]$saved.metadataOnly
            $AllowDuplicateName = [bool]$saved.allowDuplicateName
            $started = Get-Date
            $todo = @($saved.packages | Where-Object { "$($_.decision)" -eq 'approved' -and "$($_.status)" -ne 'published' })
            if (-not $todo) {
                Write-Host "Everything $file approved is published. Nothing to do."
                return
            }
            Write-Host ''
            Write-Host ('Publishing {0} package{1} approved in {2}, one at a time.' -f $todo.Count, $(if ($todo.Count -ne 1) { 's' } else { '' }), $file) -ForegroundColor Cyan
            $stopped = ''
            for ($i = 0; $i -lt $todo.Count; $i++) {
                $package = $todo[$i]
                Write-Host ''
                Write-Host ('[{0}/{1}] {2}' -f ($i + 1), $todo.Count, $package.name) -ForegroundColor Cyan
                $drift = Get-BatchDrift -Package "$($package.package)" -PackageSha256 "$($package.packageSha256)" `
                             -Manifest "$($package.manifest)" -ManifestSha256 "$($package.manifestSha256)"
                $entry = if (-not $stopped -and -not $drift) {
                    New-BatchEntry -Folder "$($package.folder)" -Path "$($package.package)" -TargetAppId "$($package.chosenAppId)"
                }
                $difference = if (-not $entry) { '' }
                              elseif (-not $entry.Plan) { "it cannot be published as it was approved: $($entry.Blocked)" }
                              else { Compare-BatchPlan -Package $package -Plan $entry.Plan }
                if ($stopped) {
                    $package.status = 'not run'
                    $package.message = $stopped
                    Write-Host "  Not run: $stopped" -ForegroundColor Yellow
                }
                elseif ($drift -or $difference) {
                    $package.status = 'changed'
                    $package.message = $(if ($drift) { "$drift It was not published; plan and review it again." }
                                         else { "Since it was approved, $difference. It was not published; plan and review it again." })
                    Write-Host "  $($package.message)" -ForegroundColor Yellow
                }
                elseif ($PSCmdlet.ShouldProcess($entry.Plan.ProcessTarget, $entry.Plan.ProcessAction)) {
                    $outcome = Invoke-BatchPublish -Plan $entry.Plan
                    $package.status = $outcome.Status
                    $package.message = $outcome.Message
                    if ($outcome.Result) {
                        $package.result = [ordered]@{ action = $outcome.Result.Action; appId = $outcome.Result.AppId; contentVersion = $outcome.Result.ContentVersion
                                                      portalUrl = $outcome.Result.PortalUrl; at = (Get-Date).ToString('s') }
                        $outcome.Result
                    }
                    if ($outcome.Stop) { $stopped = "$($package.name) failed on the sign-in or on permissions, which would stop every package the same way." }
                }
                if (-not $WhatIfPreference) { Save-BatchFile -File $file -Document $saved }
            }
            if ($WhatIfPreference) { return }
            Write-BatchSummary -Records @($saved.packages) -BatchFile $file -Started $started
        }
    }

    process {
        # A batch file approved earlier: what it approved, and nothing else
        if ($Batch) { Invoke-SavedBatch -BatchFile $Batch; return }

        # Several package folders - or a wildcard or a name that finds several - are a batch:
        # planned together, reviewed one at a time, published one at a time
        $folders = @(Resolve-PackageFolder -Value $SourceFolder)
        if ($folders.Count -gt 1) {
            Assert-BatchArgument
            Invoke-PublishBatch -Folders $folders
            return
        }

        # One package: planned, the settings an update changes said, and run
        $plan = Get-PublishPlan -Path $Path -SourceFolder $(if ($folders) { $folders[0] }) -ManifestPath $ManifestPath
        if ($plan.IsUpdate -and $plan.Current) {
            Write-AppChange -Changes $plan.Changes -ContentToo:($plan.Kind -eq 'Win32' -and -not $plan.MetadataOnly)
        }
        if (-not $PSCmdlet.ShouldProcess($plan.ProcessTarget, $plan.ProcessAction)) { return }
        Invoke-PublishPlan -Plan $plan
    }
}

# Run directly when invoked with -Path, -ManifestPath, -SourceFolder (one package folder or
# several) or -Batch; dot-source the file to only load the function.
if ($PSBoundParameters.ContainsKey('Path') -or $PSBoundParameters.ContainsKey('ManifestPath') -or
    $PSBoundParameters.ContainsKey('SourceFolder') -or $PSBoundParameters.ContainsKey('Batch')) {
    Publish-IntuneWinApp @PSBoundParameters
}
