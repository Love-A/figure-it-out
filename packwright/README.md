# Packwright

Package a Windows application and publish it to Microsoft Intune — from a window or from a script.

Point it at the installer you got from a vendor and it works out the silent switches, writes the detection rule from the app's own uninstall entry, builds the `.intunewin` and creates the Win32 app in Intune. Or pick an app from the **Microsoft Store** or the **WinGet repository** and let each device install it with WinGet. Everything it decides is visible and editable first, and it all lands in a plain `app.json` you can commit, review and replay.

Six PowerShell scripts — the GUI in two files — and no dependencies beyond `Microsoft.Graph.Authentication`:

1. **`Packwright.ps1`** — the GUI: a guided wizard for occasional packagers and a full editor for everyone else. Start it with `.\Packwright.ps1` (optionally `-SourceFolder <path>`, `-Installer <file>`, or `-Wizard`). Its WinGet part — the WinGet dialog, the WinGet card in the editor and the runtime package — is **`Packwright.WinGet.ps1`**, which it reads, with `New-WinGetPackage.ps1`, the first time a session needs WinGet. Keep the two files together; it is not run on its own.
2. **`Build-IntuneWinApp.ps1`** — packages a source folder into `.intunewin` using Microsoft's **IntuneWinAppUtil.exe** (downloaded automatically when missing), with logging, backups and safe overwrite handling.
3. **`Publish-IntuneWinApp.ps1`** — creates or updates the Win32 app in Intune via Microsoft Graph: metadata, detection and requirement rules, dependencies, chunked content upload, commit. Idempotent with `-Update`, so the same spec can be applied from a scheduled task or a pipeline. Several package folders at once are planned together and reviewed one at a time before any is published. Also publishes Intune's own Microsoft Store app type.
4. **`New-WinGetPackage.ps1`** — writes a package folder that installs an app with WinGet, from the Microsoft Store or the community repository, with the detection rule taken from the app's manifest; and the *WinGet runtime* package every device needs once. See [Apps from WinGet](#apps-from-winget--the-microsoft-store-or-the-community-repository).
5. **`Test-IntuneWinApp.ps1`** — installs or uninstalls any package on this computer the way Intune would (as SYSTEM, from a copy, started from a 32-bit process) and checks the requirement and detection rules. See [Test on this computer](#test-on-this-computer).
6. **`New-InstallerPackage.ps1`** — the wizard on the command line: a package folder from a vendor's `.msi` or `.exe`, with the silent switches, the app's name, publisher and version, its icon and — for an MSI — the detection rule filled in. See [On the command line](#on-the-command-line).

For an AI agent working in this folder, [AGENTS.md](AGENTS.md) is the short path from *"package this app"* to a published one.

All of them read **`Packwright.Package.ps1`**: what Packwright knows about a package folder — which file it installs from, the commands `app.json` may leave out, and what can be shown to be wrong before publishing. It is not run on its own; keep it with the others.

**Requirements:** Windows with PowerShell 7+, and an Intune tenant you may create apps in. `Install-Module Microsoft.Graph.Authentication -Scope CurrentUser` covers the only dependency — run it **from `pwsh`, as the account that will run Packwright, unelevated**. From Windows PowerShell 5.1 it installs into `Documents\WindowsPowerShell\Modules`, which PowerShell 7 does not read; elevated with `-Scope CurrentUser` it installs into the administrator's profile instead of yours. Both look like a successful install and then like a missing module. A third case behaves the same way: on a machine where Documents is redirected, `-Scope CurrentUser` puts the module in the **network home directory**, where it is found but may not load. `-Scope AllUsers` from an elevated `pwsh` puts it on the local disk and avoids all three. Packwright names the path it found and repeats PowerShell's own reason when a load fails. To see what this PowerShell actually has:

```powershell
$env:PSModulePath -split ';'; Get-Module -ListAvailable Microsoft.Graph.Authentication | Select-Object Version, Path
```

Start it with `pwsh`, not `powershell`. *Run with PowerShell* in Explorer hands a `.ps1` to Windows PowerShell 5.1, and all five scripts stop there with a single sentence telling you so — the studio in a dialog as well, since a double-click leaves no console to read. Keep the scripts saved as **UTF-8 with BOM**: without one, 5.1 decodes the em dashes as ANSI and dies in parse errors before it reaches that message. The self-test checks the BOM is still there.

Packwright gets a taskbar button and an icon of its own instead of sharing PowerShell's. To start it from the taskbar next time, right-click that button and choose **Pin to taskbar**. The pin runs `pwsh -STA -File` on the script where it was when you pinned it, so pin it again if you move the folder.

### The GUI in one screen

It opens on a **start screen** with three choices — *I have an installer file* (guided wizard), *Install it with WinGet* and *I have a package folder* — plus your recent packages. You can also drop a package folder, an installer or an install script straight onto the window; a script opens the folder around it with that script already chosen as the setup file.

![The start screen: three ways to start a package, and the packages opened recently](docs/images/start-screen.png)

Once a package is open, the editor shows everything the Intune app will contain:

![The editor with a 7-Zip MSI package: app information, an MSI detection rule in plain language, a Company Portal preview, the logo and a ready-to-publish checklist](docs/images/editor.png)

- **App information** — name, publisher, version, description, each with a tag saying where the value came from (`app.json` / `PSADT` / `MSI` / `installer` / `edited by hand`).
- **Detection** — written in plain language ("Intune reads DisplayVersion under the registry key 7-Zip and treats the app as installed when it is at least 24.08"), with one button — **Find the app on this computer...** — that generates the rule for you. The raw Intune fields live behind *Change detection method* for when you need them.
- **Advanced** — install/uninstall commands, run-as, restart behaviour, architecture, minimum Windows and the setup file, collapsed by default because most packages never need them. The setup file can be an `.exe`, an `.msi` or a `.ps1`/`.cmd`/`.bat` — see [Packaging a folder that installs with a script](#packaging-a-folder-that-installs-with-a-script).
- **Preview** — how the app will look in the Company Portal, live as you type.
- **Logo** — *Use the app's own icon* extracts the real icon (up to 256×256) from the installed app or the package payload; or choose a png/jpg.
- **Ready to publish** — a live checklist of what Intune requires, plus what this package can be shown to have wrong. Nothing is a surprise at publish time: if something is missing, the field is highlighted and focused instead of a dialog appearing. Below the checklist, anything that is *probably* wrong is stated in ⚠ lines that never block — see [Reusing a package folder for the next release](#reusing-a-package-folder-for-the-next-release).
- **Installed with WinGet** — only for a WinGet package: where the app comes from, the version devices get and the next one there is, and whether its scripts are still the ones Packwright wrote.

**Test on this computer** in the action bar installs or uninstalls the package here the way Intune would — see [Test on this computer](#test-on-this-computer).

**Help** in the header (or **F1**) opens a short usage guide written for whoever is packaging the app — what Intune insists on, how detection works and what to do when a publish fails — with a button to open this README for the full picture. The guide lives in `$script:HelpTopics` at the top of the help region in the script; keep it short, and leave setup, sign-in and command-line detail here in the README.

Then **Publish to Intune** builds the `.intunewin` and creates the app, with a live log, progress and **Cancel**. Closing the window while that runs is asked about first — the run ends with the window, and an interrupted publish can leave an app in Intune with no content. A confirmation dialog repeats the name, version and detection rule first. Corrections are always written back to `app.json` in the package folder, so the GUI and the command line stay interchangeable.

**If the app already exists in Intune:** publishing stops before anything is created — the easy mistake when re-publishing. Under *Advanced* you can instead choose to **update it** (this package becomes a new version of that app, assignments kept) or to create a second app anyway. On the command line those are `-Update` and `-AllowDuplicateName`.

## Guided mode — from vendor installer to published app

Made so that a stand-in with little packaging experience can publish a simple app. Pick **"I have an installer file"** on the start screen (or start with `-Wizard` / `-Installer <file>`) and a five-step wizard runs the whole flow:

![Step 1 of the wizard: the 7-Zip MSI is recognised, with its product name and version, and its silent install switches are filled in](docs/images/wizard.png)

1. **Installation file** — point at the `.exe`/`.msi` you got from the vendor. The tool identifies the installer engine and prefills the silent commands: MSI (`/qn`), Inno Setup (`/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-`), NSIS (`/S`), InstallShield (`/s /v"/qn"`), WiX Burn (`/quiet`). Name/publisher/version are read from the MSI properties or the exe's version info. You also pick where package folders are created (prefilled from **Settings**, see below). If you go back and pick a different file, everything the tool derived from the old one — commands, hint, MSI product code, extracted logo, suggested folder name — follows the new file; anything you typed yourself is left alone, with a note saying so.
2. **App information** — how the app will appear in Intune/Company Portal, plus the install/uninstall commands. Everything prefilled where possible, everything editable.
3. **Detection** — for MSI the product code is used automatically. For exe installers, click **"Choose installed program..."**: a searchable list of this computer's Apps & features entries; picking the app generates the uninstall-key registry rule (`DisplayVersion` ≥ version, WOW6432Node handled) and harvests a silent uninstall command from `QuietUninstallString` when available. If the app isn't installed yet, run the installer once on your machine first — that's the whole trick. Detection can also be deferred, but publishing stays blocked until it's set.
4. **Logo** — optional Company Portal icon.
5. **Summary** — creates the package folder (installer copied in, `app.json` written) and either opens it in the studio for review or builds and publishes to Intune in the same run.

The same installed-programs picker is available in the editor as **"Find the app on this computer..."**. The wizard's output is a plain package folder with `app.json`, so it works identically with the scripts.

### On the command line

**`New-InstallerPackage.ps1`** makes the same package folder from the same functions, without the window — for a script, or an AI agent working in this folder:

```powershell
.\New-InstallerPackage.ps1 -Installer "$HOME\Downloads\7z2606-x64.msi"
```

It identifies the installer and fills in its silent install command, reads the name, publisher and version out of it, takes its icon as `icon.png` (an `.exe`'s own icon, the product icon an MSI shows in Apps and features — read, never run), creates `<PackageRoot>\<Name> <Version>` (the studio's package folder unless `-PackageRoot` says otherwise; the version is left off when the name already has it, as `7-Zip 26.06 (x64 edition)` does), copies the installer in and writes `app.json`. An installer on a share is read from a copy on this computer, since Windows Installer may refuse to open an MSI there; the original is left where it is. It then prints what the package still lacks, with the checks Publish makes, and the commands that come next. `-Name`, `-Publisher`, `-Version`, `-Description`, `-InstallCommand`, `-UninstallCommand` and `-FolderName` override what it reads; `-Force` writes into a folder that already holds files.

An MSI package is ready to publish as it comes out. An `.exe` has no product code, so its detection rule is the step left — the command line's *Choose installed program*:

```powershell
.\Test-IntuneWinApp.ps1 -SourceFolder "$HOME\IntunePackages\Notepad++ 8.9.9.1" -Elevate -WriteDetection
```

installs it here the way Intune would and writes the rule into `app.json` from the entry the install added to Apps and features — its uninstall key, and `DisplayVersion` at least the version installed — with a silent uninstall command from the entry's `QuietUninstallString` (or its msiexec product code) when `app.json` has none. See [Test on this computer](#test-on-this-computer).

Check the name, publisher and version it read before publishing. An installer says what its vendor wrote, and that is not always what belongs in the Company Portal: Notepad++'s installer gives its version as `8.991` for 8.9.9.1, and an e-mail address as the publisher.

![Find the app on this computer: the Apps & features list filtered to 7-Zip, ready to write the detection rule from its uninstall entry](docs/images/find-the-app.png)

Run `.\Packwright.ps1 -TestLoad` to build every window and run the headless self-test suite without showing the UI — useful after any change. Run it that way, not as `pwsh -File Packwright.ps1 -TestLoad`: the two differ in scope handling, and a handler written as a `.GetNewClosure()` fails only under the first (a closure gets a module scope of its own, where the functions in the file are out of reach). A self-test reads the source for that pattern, since no run can be relied on to hit it. It prints a PASS/FAIL line per check and exits non-zero on failure. Set `PACKWRIGHT_TESTPACKAGES` to a semicolon-separated list of your own package folders to have them opened as part of the run.

The suite finishes with an **end-to-end build**: the same run body the Publish button uses, in a real runspace, dot-sourcing both engines and calling `IntuneWinAppUtil.exe` for real (no publishing). That is the only path the rest of the suite cannot reach, and the bugs that cost the most have lived in it. It runs whenever `IntuneWinAppUtil.exe` is already next to the script or in `C:\IntuneWinAppUtil`; otherwise it is skipped, and `PACKWRIGHT_TESTBUILD=1` lets the engine download the tool so it can run anyway.

## Apps from WinGet — the Microsoft Store or the community repository

Pick **Install it with WinGet** on the start screen, choose where the app comes from, and search. The package holds a few scripts and the app's icon, and each device installs the app with WinGet when Intune tells it to.

![New package from WinGet: Microsoft PowerToys found in the Microsoft Store, with how Intune will deliver, install and detect it](docs/images/winget.png)

**Two sources, and the difference matters:**

| | Microsoft Store (`msstore`) | WinGet community repository (`winget`) |
|---|---|---|
| Who vets it | Microsoft certifies every app | Volunteers review manifests on GitHub |
| Where the installer comes from | The Store's own servers — for Win32 apps from the Store (ids starting `XP`) too — checked against a SHA-256 | Each publisher's own site, checked against the SHA-256 in the manifest |
| Versions | Only the newest | Every version still listed; Packwright pins one |
| Updates | MSIX apps: the Store keeps them current. Win32 apps: their own updater, if any | Pick the next version in Packwright and publish again |

An organisation that wants nothing but the curated Store says so once, in **`Packwright.policy.json`** next to the scripts — see [Allowing only the Microsoft Store](#allowing-only-the-microsoft-store).

**What Packwright works out from the manifest**, before anything is installed anywhere:

- **SYSTEM or the signed-in user.** An installer that installs per user runs as the user; one that installs for every user runs as SYSTEM. (A per-user installer run as SYSTEM installs into SYSTEM's own profile, where nobody sees it, and reports success.)
- **Exactly which installer.** The architecture and the installer type are passed to winget (`--architecture x64 --installer-type wix`). Intune's x64 includes ARM64 devices, and an ARM64 device left to choose takes the arm64 installer — a different product code, a detection rule that never matches, a reinstall every day. 7-Zip has an `.exe` and an `.msi` for x64, and winget would take the `.msi`.
- **The detection rule**, on something that outlives the version installed today. Apps update themselves, and a rule on today's product code stops matching the day one does: Intune installs on top, WinGet answers that a newer version is already there, and the device reports a failure. So it is the MSIX package family for a Store app; an MSI's **upgrade code**, which stays the same from release to release; an uninstall key with no version in it (7-Zip's `7-Zip`); and for everything else the device asks **WinGet** itself (`winget list --id`), which recognises the app the way `winget upgrade` does. A pinned package is detected as *that version or newer*, so publishing the next version as an update upgrades the devices. No test install needed.
- **What cannot work:** a Store app that is not free, or not offered in the devices' market, is refused with the reason. The market is the **country or region set in Windows** on the computer packaging, unless `storeMarket` in the policy says otherwise.

The dialog shows all of this before anything is written — the `winget install` command each device will run, how it is detected, and anything worth a second look.

**How it is delivered.** A community app is always a Win32 app. A Store app can be either:

- **a Win32 app with WinGet scripts** (default) — logs, retries, a detection rule you can see and test, and the same model as every other Win32 app; or
- **Intune's own Microsoft Store app type** — nothing to build or upload, and Intune installs, detects and updates it itself. **Choose this where the Microsoft Store app is blocked on the devices** (for example *Turn off the Store application*): WinGet's command line then refuses every Store install with `0x8A15001B`, while Intune's own Store app type is not affected, because Intune drives WinGet through an interface that skips that check.

**The package folder** holds `Install-WinGetApp.ps1`, `Uninstall-WinGetApp.ps1`, `Require-WinGetRuntime.ps1`, a `Detect-WinGetApp.ps1` when the rule is a script, the app's icon and `app.json` — whose `winget` block is what all of it is written from.

**The icon** comes from the first place that has one at a size the Company Portal shows sharply (128 px), the best one found otherwise: the Microsoft Store (for its Win32 apps, the `XP` ids, from the app's page in the web Store), the manifest, the app when it is installed on this computer, and else the installer itself — downloaded, checked against the manifest's SHA-256, read without being run, and deleted again; an MSI without an icon is followed by the app's `.exe`. Installers over 200 MB are not fetched for an icon. **Use the app's own icon** under Logo does the same for a package that has none yet. The install command names the source and the id, so the Intune portal shows where every app comes from:

```
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Install-WinGetApp.ps1" -Id 7zip.7zip -Source winget -Version 26.04 -Scope machine -Architecture x64 -InstallerType wix
```

### What the scripts do on the device

Intune starts the install command from a **32-bit** process, under **Windows PowerShell 5.1**, as SYSTEM (or as the user). The scripts are written for exactly that — plain ASCII, 5.1 syntax, saved with a BOM so a name with å, ä or ö survives — and they:

1. start again as **64-bit**, with the arguments exactly as Intune passed them (the 32-bit PowerShell sees `Program Files (x86)` as Program Files and cannot load the AppX cmdlets);
2. stop with `0x8A15003A` when App Installer, its command line or the source is **turned off by policy** on the device, naming the policy;
3. find **`winget.exe` the way SYSTEM has to** — SYSTEM has no `winget` command, so it runs the newest `winget.exe` in the App Installer folder under `WindowsApps` by its full path — and check that it **starts** (started that way it needs the Visual C++ runtime, and dies with `0xC0000135` without it) and is at least **1.29.280**;
4. wait, **ten minutes at most, for WinGet's install lock**. WinGet runs one installation at a time: before it starts an installer, `winget.exe` waits for a lock another installation may hold, for as long as that takes, and says nothing while it waits when its output is captured. One installation that never lets go — an installer that hangs, a stuck WinGet COM server — would leave every later one on the device at *Installing* until Intune gives up after an hour. The script looks at the lock first, waits for it where the log shows it, and after ten minutes ends with `1618` without starting winget, naming the winget, WinGet COM server and Windows Installer processes running then;
5. install with `--source X --dependency-source X`: the app and everything it pulls in come from that one source, with no fallback to another configured one. winget gets **until 55 minutes have passed**, inside Intune's own limit of 60: one still running then is stopped — not the installer it started, which could be left half done — and the run ends with `1618`, so Intune tries again rather than reporting only a timeout;
6. turn WinGet's result into what Intune acts on:

| Exit code | Means | Intune |
|---|---|---|
| `0` | Installed — also when WinGet finds it already installed, or a newer version | Success; the detection rule has the last word |
| `1618` | Not ready yet: WinGet missing or too old, another install running or holding WinGet's install lock for ten minutes, winget stopped at the 55-minute limit, the app in use, no network, a download that failed | Tries again after 5 minutes, three times |
| `3010` / `1641` | A restart finishes it / the installer started one | Soft / hard reboot |
| `0x8A15…` | WinGet's own error, passed through | Failed — look it up with `winget error 0x8A150011` |

Everything is logged to `%ProgramData%\Microsoft\IntuneManagementExtension\Logs\Packwright-WinGet-<id>.log` (with WinGet's own log and the installer's beside it), so **Collect diagnostics** brings it along. A per-user install that cannot write there logs to `%TEMP%`.

The detection and requirement scripts write their answer and nothing else, and never anything to the error stream — Intune reads any output as *detected*, and anything on the error stream as *not installed*.

Uninstalling goes by the WinGet id; when WinGet cannot — the source has been turned off since, say — it falls back to the product code, and for an MSIX app to removing the app package for every user. It waits for the install lock and stops winget at the time limit the same way.

### The WinGet runtime package

Every device needs WinGet that works for SYSTEM: App Installer **1.29.280 or later** (the first that installs a Store app for every user as SYSTEM and provisions it), and the Visual C++ runtime. Most Windows 11 devices have the first; an image often lacks the second; a device where Store updates are blocked has an old App Installer for ever.

**Create the WinGet runtime package** (in the WinGet card or the WinGet dialog) builds one Win32 app that sees to both, from the latest winget-cli release on GitHub and Microsoft's Visual C++ runtime — about 330 MB, each file checked against its published SHA-256 and Microsoft's signature before it goes into the package. On a device it installs only what is missing or older, provisions App Installer so every user gets it, and checks that winget then starts. It removes nothing when uninstalled. **Publish it once and assign it to all devices**, and add it to the Enrollment Status Page's blocking apps so new devices have it before their user apps arrive.

Each WinGet app waits for it through a **requirement rule** (`Require-WinGetRuntime.ps1`): on a device without a ready WinGet the app is *not applicable* rather than failed, and is installed once the runtime has run. That is the default for a reason. The alternative — making each app **depend** on the runtime app (`"runtimeLink": "dependency"`) — guarantees the order, but Intune counts every app that shares a dependency into one graph of **at most 100 apps**, so it stops at about 99 WinGet apps; and the Company Portal hides the uninstall button for any app with a dependency. Packwright never sets both: a requirement that waits for the runtime would keep Intune from ever installing the dependency that provides it.

### Allowing only the Microsoft Store

Copy [`Packwright.policy.example.json`](Packwright.policy.example.json) to **`Packwright.policy.json`** next to the scripts, and keep it with them:

```json
{ "winget": { "allowedSources": [ "msstore" ] } }
```

`allowedSources` is the one key a policy file must have. The others are optional, and the example file explains each: `defaultSource`, `storeMarket` (two letters, for when the devices are in another country than the people packaging), `storeLocale`, `storeDelivery`, `runtimeLink` and `runtimeAppName`.

Then nothing from the community repository is offered, written or published — and it is checked in four places, so a script, a hand-edited `app.json` or another copy of the studio does not get round it:

1. **the studio** offers only the Store, and says why;
2. **`New-WinGetPackage.ps1`** refuses to write a community package;
3. **`Publish-IntuneWinApp.ps1`** checks the policy again before anything is created — whoever runs it — and, because a script changed by hand can install from anywhere whatever its command line says, refuses scripts and commands that are not the ones Packwright wrote;
4. **the script on the device** takes only `msstore` or `winget` and always installs with `--source msstore --dependency-source msstore`.

A policy file that cannot be read allows **nothing** — "msstore only" with a stray comma did not mean "everything" — and neither does one without `allowedSources`, so a misspelled key cannot open everything up. Keys are read whatever their case; one Packwright does not know is pointed out. The Settings dialog shows what the policy says.

`Packwright.policy.json` is a guardrail for the people packaging, not a lock on the devices. The lock is App Installer's own policy, in the Settings catalog under *Administrative Templates > Windows Components > Desktop App Installer*: **Enable App Installer Default Source = Disabled** takes the community repository away from every winget on the devices, manual use included, and **Enable App Installer Microsoft Store Source** must stay enabled. The scripts read those policies and say which one stopped them.

### Things to know

- **The Store app blocked by policy** stops WinGet's command line, not Intune's Store app type — see above. Packwright warns when this computer has that policy.
- **Pinned versions disappear.** The community repository drops a version when its download link breaks. The WinGet card says when the pinned version is no longer listed, and when there is a newer one: pick it and publish again with *Update* — commands, scripts, detection and the version label all follow.
- **"Latest" is decided per device**, on the day it installs. Intune does not upgrade it after that.
- **SYSTEM uses the machine proxy** (WinHTTP), not the user's. A device behind a proxy that needs a signed-in user cannot download.
- **Installer language**: SYSTEM's language decides which localized installer winget picks. Add a `"locale"` such as `"de-DE"` to the `winget` block to choose.
- **One market per package.** The Store sells per country. A Store app is checked against one market when it is packaged; a device set to a country where the Store does not offer it fails with `0x8A150010`, and its log says so. With devices in several countries, check the app is offered in each.
- **Detection by asking WinGet** is the fallback for an app whose manifest names nothing lasting. It needs WinGet on the device — which the requirement rule already sees to — takes a few seconds per check, and for a Store app reaches the Store's catalog. [Test on this computer](#test-on-this-computer) shows what it finds.

On the command line:

```powershell
.\New-WinGetPackage.ps1 -Search whiteboard -Source msstore                  # find an id
.\New-WinGetPackage.ps1 -Id 9MSPC6MP8FM4 -Source msstore                    # a Store app
.\New-WinGetPackage.ps1 -Id 7zip.7zip -Source winget -Version 26.04         # pinned
.\New-WinGetPackage.ps1 -Id 9MSPC6MP8FM4 -Source msstore -Delivery store    # as Intune's Store app type
.\New-WinGetPackage.ps1 -Runtime                                            # the WinGet runtime package
.\New-WinGetPackage.ps1 -Refresh "C:\IntunePackages\7-Zip 26.04"            # its scripts up to date
.\New-WinGetPackage.ps1 -Refresh "C:\IntunePackages\7-Zip 26.04" -Version 26.05   # another version
```

The folder it writes builds and publishes like any other — or, for Intune's Store app type, publishes with `Publish-IntuneWinApp -ManifestPath <folder>\app.json` alone.

**`-Refresh`** does from the command line what the WinGet card does in the studio. Alone, it writes a package's scripts again from this Packwright's templates — what a package made before a newer runner needs, and what **Refresh the scripts** does. With `-Version` (or `-Latest`), a community package moves to that version first: the `winget` block, the commands, the detection rule and the version label follow that version's manifest, and everything else in `app.json` — name, description, icon, the app it was published as — stays. Either way the devices get it when it is published as an update: `.\Publish-IntuneWinApp.ps1 -SourceFolder <folder> -Update`.

## Test on this computer

**Test on this computer** in the action bar (or `Test-IntuneWinApp.ps1` from an elevated `pwsh`) installs the package here the way Intune would:

- from a **copy** of the package folder, as Intune extracts it, with that as the working directory — in `%ProgramData%\Packwright\Test`, which only SYSTEM and administrators can change, as with Intune's own `IMECache`;
- as **SYSTEM** through a one-off scheduled task — or, for an app that installs per user, as the person signed in at the console, never as the administrator who elevated;
- started from a **32-bit** `cmd.exe`, so `powershell.exe` in a command is the 32-bit PowerShell, as on a device;
- with the **requirement rules** checked first (an app that is not applicable is not run) and the **detection rule** checked before and after, in that same account and as 32-bit PowerShell where a rule says `runAs32Bit` — an app already detected is not installed again, as Intune would not;
- with what `app.json` leaves out filled in as [publishing](#app-settings--appjson) fills it in, by the same functions — a PSADT, MSI or script package's commands, an MSI's product code — so a package that publishes without them tests without them;
- judged as Intune judges it: by the **exit code** first (0, 1707, 3010 and 1641 succeed, 1618 is tried again, anything else failed, whatever the detection then finds — with the package's own `returnCodes` on top, as published), and only after a success by the detection rule — waiting for the command itself, not for anything it leaves running, and for as long as `maxRunTimeInMinutes` gives it (60 minutes when `app.json` does not say).

It reports the exit code and what it means, the detection result, the Apps and features entries the install added, and the WinGet log for a WinGet package. When the detection rule did not find the app, Packwright offers to write the rule from the entry the install added. The app really is installed; the same button's **Uninstall** removes it, which tests the uninstall command too.

```powershell
.\Test-IntuneWinApp.ps1 -SourceFolder "C:\IntunePackages\7-Zip 26.04"
.\Test-IntuneWinApp.ps1 -SourceFolder "C:\IntunePackages\7-Zip 26.04" -Action Uninstall
```

**`-WriteDetection`** writes the detection rule into `app.json` from what the install added — what the studio offers after a test whose rule did not find the app. It writes only when the install succeeded, the rule did not find the app, and exactly one entry was added to Apps and features; otherwise it says why not, and lists the entries when there were several to choose between. An uninstall command `app.json` lacks is taken from the same entry when it has a silent one. An `app.json` that cannot be read is left as it is.

```powershell
.\Test-IntuneWinApp.ps1 -SourceFolder "C:\IntunePackages\Notepad++ 8.9.9.1" -Elevate -WriteDetection
```

From a `pwsh` that is not elevated, add **`-Elevate`**: Windows asks for administrator rights — an administrator's sign-in, where your own account is not one — the test runs in a window of its own, and its result is shown where you started it. Saying no is not an error: nothing is run, and the result says *Not tested*. The test is never a step that building or publishing waits for.

```powershell
.\Test-IntuneWinApp.ps1 -SourceFolder "C:\IntunePackages\7-Zip 26.04" -Elevate
```

## Reusing a package folder for the next release

7-Zip 24.08 → 25.01 is the same package with three things changed, so the way to do it is to copy the folder, drop the new binary in beside the old one, delete the old one, and open the copy. `app.json` comes with it and everything you already decided is still there.

The three things that must change are exactly the three that a copy carries over silently, and each of them fails *after* publishing rather than during it. So Packwright checks them:

| What the copy keeps | What it does if left | Where it shows |
|---|---|---|
| `installCommandLine` naming the old file (`"7z2408-x64.exe" /S`) | Intune runs a file that is not in the package — every device fails | **Checklist**, blocking: *The install command runs 7z2408-x64.exe, which is not in this package* |
| An MSI rule holding the previous MSI's product code | Detection never matches what was installed | **Checklist**, blocking: the rule is not counted as finished |
| `detectionValue` left on the old version (`DisplayVersion ≥ 24.08`) | Intune finds the old release, calls the app installed, and the upgrade never runs — reported as success | **⚠ line**, not blocking |

Picking the new file under *Advanced → Setup file* does most of it for you: the commands are re-derived, a command naming the file you just replaced is rewritten (a hand-edited one that still runs something present in the folder is left alone, as before), and an MSI product code follows the new MSI. Editing the version carries the detection comparison with it whenever that comparison was the version — so bumping 24.08 to 25.01 in one field moves the rule too, and the log says it did.

Only what can be proven wrong blocks the publish. The rest is stated in ⚠ lines under the checklist and left to you:

- the detection rule compares against a different version than the package is labelled with
- the setup file reports a different version than the package is labelled with (`24.08` and `24.8.0.0` count as the same release — the MSI pads, the vendor does not)
- the uninstall command still removes the product code of the MSI that was replaced

**Publishing from the command line makes the same checks.** They live in `Packwright.Package.ps1`, which the studio and `Publish-IntuneWinApp.ps1` both read, so a copied folder published with `Build-IntuneWinApp -PassThru | Publish-IntuneWinApp` stops at the same mistakes, before anything is created in Intune, and prints the ⚠ lines as warnings:

```
Not published: The install command runs 7z2408-x64.exe, which is not in this package. Nothing was created or changed.
```

What the folder holds is only judged when Publish knows the folder: `-SourceFolder`, which the build's output carries down the pipeline. Given a `.intunewin` and `-ManifestPath` alone, the commands go out unchecked, as before.

An `app.json` is also just a file, so the other way round works too: keep it in git, and `Publish-IntuneWinApp -Update` applies the same spec as often as you like. See [Idempotent publishing](#idempotent-publishing--update).

## Settings — where Packwright keeps things

**Settings** in the header opens them, and the first run asks once, so nobody has to go looking for the JSON file after something has already failed. Both live in `%APPDATA%\Packwright\settings.json`.

| Setting | What it is | Default |
|---|---|---|
| `PackageRoot` | Where the wizard creates a folder per package (installer + `app.json`). | `%USERPROFILE%\IntunePackages` |
| `OutputRoot` | Where built `.intunewin` files are written. | `Output`, next to the script |

Both defaults are on a **local disk** deliberately. On a managed machine Documents is usually redirected to a network home directory, and packaging from there fails in ways that name the wrong culprit: the WindowsInstaller COM object refuses to open the MSI (`Could not read MSI properties from ...`), and `IntuneWinAppUtil.exe` reports `ERROR The setup file you specified cannot be accessed` — while still exiting 0, so the build only fails at the point where no `.intunewin` turns up. `%USERPROFILE%` stays local even when Documents does not, which is why the default hangs off it rather than off `MyDocuments`. The settings dialog says so if you point either folder at a share, and the build log repeats it for a package opened by hand from one.

Paths are resolved with `.ProviderPath`, never `PathInfo.Path`: for a UNC path the latter is provider-qualified (`Microsoft.PowerShell.Core\FileSystem::\\server\share\...`), `Join-Path` carries the prefix along, and nothing outside PowerShell can open the result. The self-test scans all three scripts for that mistake.

## Quick start

```powershell
# A package folder from a vendor installer: silent switches, name, version, icon, and an MSI's detection rule
.\New-InstallerPackage.ps1 -Installer "$HOME\Downloads\7z2606-x64.msi"

# One-off build (setup file is auto-detected for PSADT, MSI and single-install-script packages)
.\Build-IntuneWinApp.ps1 -SourceFolder "C:\psadt\7-zip"

# Build AND publish to Intune in one command (-Update: a new version of the app it was published as)
.\Publish-IntuneWinApp.ps1 -SourceFolder "C:\psadt\7-zip" -Update

# Several packages: planned together, reviewed one at a time, the approved ones published one after the other
.\Publish-IntuneWinApp.ps1 -SourceFolder "C:\psadt\7-zip", "C:\psadt\vlc" -Update

# ...or as a pipeline, with the functions loaded
. .\Build-IntuneWinApp.ps1
. .\Publish-IntuneWinApp.ps1
Build-IntuneWinApp -SourceFolder "C:\psadt\7-zip" -PassThru | Publish-IntuneWinApp

# Publish an existing .intunewin
.\Publish-IntuneWinApp.ps1 -Path ".\Output\7-zip\Invoke-AppDeployToolkit.intunewin" -ManifestPath "C:\psadt\7-zip\app.json"

# Dry run — show what would be created in Intune
Build-IntuneWinApp -SourceFolder "C:\psadt\7-zip" -PassThru | Publish-IntuneWinApp -WhatIf
```

---

## Build-IntuneWinApp

### Features
- Run directly with parameters (`.\Build-IntuneWinApp.ps1 -SourceFolder ...`) or dot-source to load the function — no more editing the bottom of the script.
- Auto-detects the setup file as the studio does: the file `app.json`'s `installCommandLine` runs, else `Invoke-AppDeployToolkit.exe` (PSADT), a single `.msi`, or — in a folder with no `.msi` — a single `Install*.ps1` / `.cmd` / `.bat`. So a vendor `.exe` with an `app.json` beside it builds without `-SetupFile`, and the log says why each file was chosen. Override with `-SetupFile`, which has always taken any file: `IntuneWinAppUtil.exe` records whatever it is handed and only reads properties out of an `.msi`.
- Runs `IntuneWinAppUtil.exe` from the script folder (fallback: `C:\IntuneWinAppUtil\`). In neither place, it is downloaded from Microsoft's repository and kept only if it carries Microsoft's signature.
- Output goes to `.\Output\<PackageName>` with a per-build log file.
- Existing `.intunewin` files are renamed to `*-<timestamp>.bak.intunewin`; old backups beyond `-KeepBackups` (default 3) are pruned automatically. `-OverwriteExisting` deletes instead.
- `-PassThru` returns a result object (`IntuneWinFile`, `SourceFolder`, `SetupFile`, `SizeMB`, `Sha256`, `Duration`, `LogFile`) that pipes straight into `Publish-IntuneWinApp`.
- Accepts pipeline input for batch builds: `Get-ChildItem C:\psadt -Directory | Build-IntuneWinApp -PassThru`.
- Supports `-WhatIf` / `-Confirm`, `-Clean`, `-Quiet`.

### Parameters
| Parameter | Description |
|---|---|
| `-SourceFolder` | Folder with installation files (mandatory, pipeline input). |
| `-SetupFile` | Setup file inside the source folder — any file the package installs from, an install script included. Optional — auto-detected, `app.json`'s install command first. |
| `-OutputRoot` | Output base folder. Default: `.\Output` next to the script. |
| `-OverwriteExisting` | Delete existing `.intunewin` instead of backing it up. |
| `-Clean` | Purge the package output folder before build. |
| `-Quiet` | No console output; log file only. |
| `-PassThru` | Return a result object for the produced package. |
| `-KeepBackups` | Number of `.bak.intunewin` files to keep (default 3). |

---

## Publish-IntuneWinApp

Creates or updates the Win32 app in Intune from a `.intunewin` file:

1. Reads the package metadata (`Detection.xml`) directly out of the `.intunewin` (name, setup file, MSI info, encryption keys).
2. Decides whether this is a new app or an existing one — by display name, or `-AppId`.
3. Creates the `win32LobApp` via Graph (beta) with install/uninstall commands, detection rules, return codes, icon etc.
4. Extracts the encrypted payload and uploads it to Azure Storage in 6 MB chunks (SAS renewal handled for large packages).
5. Commits the content and points the app at the new content version.
6. Reads the app back from Intune and compares it with what was sent: *Read back from Intune: it holds every setting that was sent*, or a warning per setting Intune holds otherwise.

Apps are created **without assignments** — assign to groups in the portal afterwards.

### Idempotent publishing (`-Update`)

`app.json` is the desired state, so the same spec can be applied over and over. Given the package folder alone, Publish builds it first, so one command does both:

```powershell
.\Publish-IntuneWinApp.ps1 -SourceFolder "C:\psadt\7-zip" -Update -Confirm:$false
```

- **App missing** → created, exactly as before.
- **App exists** → a new content version is uploaded to that same app and its metadata is re-asserted from `app.json`. **Assignments are kept**, and an existing icon survives unless the manifest names one.
- **Several apps share the name** → the run stops and lists them; pass `-AppId` to say which one.

**Which app is "the app"?** After a publish, `app.json` remembers the app it became, per tenant:

```json
"intune": { "<tenant id>": { "appId": "a882dae4-…", "displayName": "Mapped drives" } }
```

The next run goes to that app, not to whatever Intune has under the name — so an app renamed in the portal is still found, where a lookup by name would find nothing and `-Update` would create a second one beside it (`-WhatIf` lists the rename the update would undo). A folder copied for the next release takes the record along and keeps finding the same app. One copied to start another app takes it along too; so once `app.json` says another `displayName` than the one it was published as, the run stops and asks for `-AppId` (that app under a new name) or for the `intune` block to be taken out (a new app). An app that has since been deleted in Intune is looked up by name again. Packages published before Publish 1.12 have no record until their next publish, and are found by name until then.

Because the app is only switched over to the new content in the very last call, a failed or cancelled upload leaves it serving the **previous** version — retrying is safe.

Without `-Update`, an existing app of the same name stops the run before anything is created, so a re-publish cannot silently produce a duplicate. `-AllowDuplicateName` deliberately creates a second app; combining it with `-Update` is refused as contradictory.

`-WhatIf` is a usable plan step: it prints whether the run would create or update (and which app id), without touching Intune. An update also lists the settings it changes, under the names `app.json` gives them, before it changes anything — with `-WhatIf` and without:

```
  Settings this changes in Intune (now -> app.json):
    displayName: 'Autopilot - Mapped drives' -> 'Mapped drives'
    version: '1.0.2' -> '1.0.3'
```

What Intune adds on its own — a maximum run time, its own order of the return codes — is not counted as a change. A name changed in the portal is, so `-WhatIf` is the way to see that an update would undo it.

### Changing settings only (`-MetadataOnly`)

A new icon, a better description, a corrected detection rule: none of them needs the package uploaded again. `-MetadataOnly` takes the settings from `app.json` and changes them on the app Intune already has, which keeps running the content version it has.

```powershell
.\Publish-IntuneWinApp.ps1 -SourceFolder "C:\IntunePackages\7-Zip 26.04" -MetadataOnly
```

No `.intunewin` is needed — the package folder (`-SourceFolder`) or `-ManifestPath` is enough. The file name and setup file of the content stay as they are, and so does anything only the package could tell, such as the commands of an MSI that `app.json` does not name. It implies `-Update`, never creates an app, and takes `-AppId` and `-WhatIf` like any update.

For automation, `-AppId` is the explicit key, and the `intune` block in `app.json` the remembered one — a display name is only unique by convention.

### Several packages in one run — plan, review, publish

Give `-SourceFolder` more than one package folder, and Publish plans them all before it asks about any of them, lets you review them one at a time, and then publishes the approved ones one after the other:

```powershell
.\Publish-IntuneWinApp.ps1 -Update -SourceFolder 'VLC*', 'Notepad++*', 'Visual Studio Code', 'DriveMapping*'
```

A name without a folder is looked for in the studio's package folder (*Settings*, `%USERPROFILE%\IntunePackages` unless changed) and then in the current folder; wildcards work, and a full path is taken as it is. A wildcard that finds several folders is a batch too.

1. **Plan.** Each folder is checked and built, its app is found in Intune and what an update would change is worked out — what `-WhatIf` does for one package. One sign-in for all of them, and nothing is changed in Intune. A table shows what each package would do; one that cannot be published is listed with the reason and left out of the review.
2. **Review.** One card per package: the app it goes to and how that app was found, the `.intunewin` and its SHA-256, what it installs, the detection rule, the settings it changes (now → `app.json`) and its warnings. **Approve**, **Skip**, or **Open in the studio** — close the studio and the package is planned and shown again. A package that would create a new app while Intune has one with a similar name — typically the app it was published as, renamed in the portal since — offers to update that app instead, and `app.json` remembers the choice.
3. **Publish.** The approved packages, one at a time, with nobody needed at the keyboard. What was approved is what is published: the `.intunewin` that was reviewed, with the settings that were reviewed. A package whose `app.json` or `.intunewin` has changed since is left out, and says so. One that fails does not stop the next — a failed update still runs its previous content — but a failed sign-in or a `403` stops the rest, since it would stop every one of them.
4. **Summary.** What became of each package, and a **batch file** in `Output\Batches` with the decisions and the results.

The batch file is how to publish later. Answer **No, later** when asked whether to publish now — or let a run end with failures — and

```powershell
.\Publish-IntuneWinApp.ps1 -Batch '.\Output\Batches\Batch 2026-11-09 141203.json'
```

publishes what was approved and is not published yet, with the switches the batch was planned with. Each package's files are checked against the SHA-256 the review saw, and its plan is made again and held against the approved one: the same app, the same settings changed. Whatever differs is left for another review rather than published. `-Batch` asks nothing, so it can run from a scheduled task once someone has read the file.

`-WhatIf` with several folders shows the plan and every package's card and stops there. `-Confirm:$false` skips the review and publishes every package that can be published — for automation, where nobody is there to answer.

### Auth — Entra app registration (`.secret`)
Authenticates app-only via an Entra app registration, configured in a gitignored `.secret` JSON file next to the script — copy [.secret.template](.secret.template) to `.secret` and fill in:

| Field | Description |
|---|---|
| `AppId` | App registration (client) id. |
| `TenantId` | Tenant id. |
| `GraphThumbprint` | Thumbprint of the app's certificate in the runner's cert store (**preferred, esp. prod**). |
| `ClientSecret` | Optional client secret for dev convenience (plaintext at rest — avoid in prod). Wins over the cert if set. |

The app registration needs the Microsoft Graph **Application** permission **`DeviceManagementApps.ReadWrite.All`** with admin consent. Explicit parameters (`-TenantId`, `-ClientId`, `-CertificateThumbprint`, `-ClientSecret`) override `.secret` fields.

Setting the app registration up once, by hand:

1. Entra portal → **App registrations** → **New registration** (single tenant is enough).
2. **API permissions** → Microsoft Graph → **Application permissions** → `DeviceManagementApps.ReadWrite.All` → **Grant admin consent** (needs Global Administrator or Privileged Role Administrator).
3. **Certificates & secrets** → upload the public key of a certificate that lives in the cert store of the account that will run the tool (`New-SelfSignedCertificate` is fine), then put its thumbprint in `.secret`.

A client secret works too and is quicker to set up, but it sits in `.secret` as plain text — keep it for testing.

If neither `.secret` nor `-ClientId` is present, the script falls back to delegated interactive sign-in (browser) with the same permission as a delegated scope. Already-connected matching sessions are reused. **Microsoft Graph PowerShell remembers that sign-in on the computer** (in `.mg` in your profile) and uses it again without a prompt until it expires — for every script that uses Graph, not just this one — so a publish often asks nothing at all. The studio's header shows the remembered account, and every publish logs the account and tenant it signed in as.

**A sign-in carries the roles the account had when it signed in.** Activate an Intune role in PIM after that, and Intune answers `403 Forbidden` (*User is not authorized to perform this operation*) until the remembered sign-in expires, which can be hours. **Sign in again** in the studio's header forgets it and opens a new sign-in in the browser, with the roles the account has now; it is also how to sign in as another account. From PowerShell: `Disconnect-MgGraph` (in a session that is connected) and `Remove-Item ~\.mg\mg.authrecord.json, $env:LOCALAPPDATA\.IdentityService\mg.msal.cache.*`, then publish again - `Disconnect-MgGraph` alone leaves the tokens Graph keeps in `%LOCALAPPDATA%\.IdentityService`, and the next request goes on using one from before PIM.

Every publish also logs **when the sign-in was made and which Entra roles it carries**, read from its own access token on the computer (the token is decoded there and sent nowhere). A `403 Forbidden` is explained from the same facts: without an administrator role in the sign-in, it says to activate the role first and sign in again — or, when the rights come from a role assigned in Intune itself, that the role needs *Mobile apps: Create* and that an assignment limited to scope tags needs `roleScopeTagIds` in `app.json`; with Intune Administrator in the sign-in, it points at Multi Admin Approval or a role too new for Intune to see yet.

`-SignIn` decides how that prompt appears. By default (`Auto`) the Graph SDK brokers it through **WAM**, which parents its window to the console window of the process — a host without one gets no prompt and an empty `InteractiveBrowserCredential authentication failed:`. `-SignIn Browser` turns WAM off (`Set-MgGraphOption -EnableLoginByWAM $false`) and signs in in the default browser instead; that is what the studio uses, because a GUI has no console window to hand over. `-SignIn DeviceCode` prints a code for <https://microsoft.com/devicelogin> — for remote sessions, and only useful from a real console, since the SDK writes that code straight to the console rather than to a PowerShell stream.

Sign-in failures stop the run. Nothing is created in Intune before there is a working Graph connection.

### App settings — `app.json`
Settings are read from an `app.json` manifest, searched for in this order:

1. `-ManifestPath`
2. `<SourceFolder>\app.json` (automatic when piping from the build)
3. Next to the `.intunewin` file

Everything has sensible defaults, so **MSI and PSADT packages can often be published without a manifest**:

| Setting | Default without manifest |
|---|---|
| Install/uninstall command | PSADT: `Invoke-AppDeployToolkit.exe -DeploymentType Install/Uninstall -DeployMode Silent`. MSI: `msiexec /i ... /qn` / `msiexec /x <productcode> /qn`. |
| Detection | MSI: product code rule. Otherwise a manifest `detection` block is required. |
| Name/publisher/version | PSADT: `AppName`/`AppVendor`/`AppVersion` from the `$adtSession` block in `Invoke-AppDeployToolkit.ps1`. Otherwise MSI metadata when available. |
| Context/restart | `system` / `suppress`. |
| Architecture / min OS | `x64`, ARM64 devices included (see below) / Windows 10 1607. |
| Scope tags | None given, so Intune files the app under *Default*. An account whose Intune role is limited to some scope tags may not create an app there and gets `403 Forbidden`: give the tags' ids, `"roleScopeTagIds": ["3"]` (Tenant administration > Roles > Scope tags shows them). |

### Packaging an .exe with PSADT — recommended pattern
An .exe installer has no MSI product code, so detection is the one thing you must provide yourself. The workflow that keeps everything in one place:

1. Fill in `AppVendor`, `AppName` and `AppVersion` in the `$adtSession` block of `Invoke-AppDeployToolkit.ps1` (you should anyway — PSADT uses them for logging) — the publish step picks them up automatically.
2. Drop a minimal `app.json` in the PSADT package folder with just the detection rule. The most robust rule for .exe installers is the app's uninstall registry key with a version comparison — it matches what *Apps & features* shows and keeps working when the app self-updates:

```json
{
  "detection": {
    "type": "registry",
    "keyPath": "HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{app-guid-or-name}",
    "valueName": "DisplayVersion",
    "detectionType": "version",
    "operator": "greaterThanOrEqual",
    "detectionValue": "1.2.3",
    "check32BitOn64System": false
  }
}
```

Find the key name under `HKLM\...\Uninstall\` (or `WOW6432Node\...\Uninstall\` for 32-bit installers — then set `check32BitOn64System: true`) on a machine with the app installed. File-version detection on the main .exe (`"detectionType": "version"` on e.g. `C:\Program Files\App\app.exe`) is a good alternative when the installer writes no uninstall key; plain `"exists"` only for version-less apps, since it can't tell an old install from a new one. Note that `app.json` in the source folder is compressed into the `.intunewin` along with everything else — harmless, and it keeps the manifest versioned with the package.

See [app.example.json](app.example.json) for an example, and [app.schema.json](app.schema.json) for every key `app.json` may have, with what each takes. Detection block variants:

```jsonc
// MSI product code (productCode optional — taken from the package)
{ "type": "msi" }

// File or folder
{ "type": "file", "path": "C:\\Program Files\\7-Zip", "fileOrFolderName": "7zFM.exe", "detectionType": "exists" }

// Registry
{ "type": "registry", "keyPath": "HKEY_LOCAL_MACHINE\\SOFTWARE\\MyApp", "valueName": "Version",
  "detectionType": "string", "operator": "equal", "detectionValue": "1.0" }

// PowerShell script (path relative to app.json)
{ "type": "script", "scriptFile": "Detect-MyApp.ps1" }
```

Beyond the detection rule, `app.json` may carry:

```jsonc
// Requirement rules: a PowerShell script that has to answer before Intune offers the app.
// A device that does not meet one reports the app as not applicable, not failed.
"requirements": [ { "type": "script", "scriptFile": "Require-WinGetRuntime.ps1", "displayName": "WinGet is ready",
                    "runAsAccount": "system", "detectionType": "boolean", "operator": "equal", "detectionValue": "true" } ],

// Dependencies on other Win32 apps, by display name or appId. Looked up before anything is
// created; set after the upload without dropping what the app already supersedes.
"dependencies": [ { "displayName": "WinGet runtime", "autoInstall": true } ],

// Shown in the Company Portal / to administrators
"privacyInformationUrl": "https://example.com/privacy", "developer": "Contoso", "informationUrl": "...", "owner": "...", "notes": "..."

// Exit codes on top of Intune's own five (0 and 1707 success, 3010 softReboot, 1641 hardReboot,
// 1618 retry): one named here takes the type given. Types: success, softReboot, hardReboot,
// retry, failed. An error such as 0x8A150011 is written as its 32-bit negative, -1978335215.
"returnCodes": [ { "returnCode": 1, "type": "retry" } ],

// How long Intune lets the install run, 1-1440 minutes (Intune's default is 60); whether the
// Company Portal offers to uninstall an available app; whether it is among the featured apps.
// Each is left as Intune has it when app.json does not say.
"maxRunTimeInMinutes": 120, "allowAvailableUninstall": true, "isFeatured": false
```

A WinGet package also has a `winget` block, which is what its commands and scripts are written from — leave it to Packwright. After a publish there is an `intune` block as well — see [Which app is "the app"?](#idempotent-publishing--update).

**Mistakes in `app.json` are said before anything is published.** A key Packwright does not read — `"insallCommandLine"` — is a warning, since its setting would be left out unnoticed; keys starting with `_` are comments and are left alone. A value Intune would refuse or misread — a run time of 2000 minutes, `"true"` in quotes, a return code type of `Success` — stops the publish before anything is created. An `app.json` that cannot be read at all — a missing comma, a path written with single backslashes — stops a publish from the command line; the studio says so when it opens the folder, and saving there keeps the unreadable file as `app.unreadable-<time>.json` beside the new one. In VS Code, the schema gives completion and the same checks while you type:

```jsonc
// settings.json
"json.schemas": [ { "fileMatch": ["**/IntunePackages/*/app.json"], "url": "file:///C:/path/to/packwright/app.schema.json" } ]
```

`minimumWindowsRelease` must use the exact ids the Intune service knows: build-number style for older releases (`1607`, `1809`, ...) and `Windows10_21H2` / `Windows10_22H2` / `Windows11_21H2` / `Windows11_22H2` for newer ones. Bare `22H2` is rejected with `400 Unknown MinimumSupportedWindowsRelease`.

`architecture` takes `x64`, `x86`, `arm64`, a comma list of them (`x86,x64`), or `neutral` for all three. It is sent to Intune as `allowedArchitectures`, and **`x64` includes ARM64**: before Intune split the two it offered every 64-bit app to ARM64 devices, and when it did split them it gave every existing x64 app ARM64 as well, so an `app.json` keeps reaching the devices it always did. `arm64` on its own limits the app to ARM64 devices, and **`x64only`** to x64 devices — for a driver, or anything else that has no ARM64 build and does not run under emulation. Unticking ARM64 in the portal instead does not last: the next `-Update` ticks it again, unless `app.json` says `x64only`.

### Packaging a folder that installs with a script
The usual shape for an application built in house: a publish step drops the program and its dependencies in a payload folder, and an `Install-App.ps1` beside them does the installing. The **setup file** is then that script.

The setup file is only what `IntuneWinAppUtil.exe` records in the package metadata and what the `.intunewin` is named after — what actually runs on the device is the install command. It still matters which one is chosen, because the application's own `App.exe` sitting in the payload is the one file in there nobody meant Intune to start.

Put an `app.json` in the payload folder and let it say so:

```json
{
  "displayName": "Acme Kiosk",
  "publisher": "IT Department",
  "version": "1.0.0.0",
  "installCommandLine": "powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\\Install-App.ps1",
  "uninstallCommandLine": "powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\\Uninstall-App.ps1",
  "detection": { "type": "script", "scriptFile": "Detect-App.ps1" }
}
```

Opening that folder picks `Install-App.ps1` as the setup file, because the manifest's install command names it — the file list is only consulted when no manifest answers the question. Without an `app.json` the choice is the one the build makes (PSADT, then a single `.msi`, then a single `Install*.ps1`/`.cmd`/`.bat`), and where none of those is certain the studio guesses the first `.exe`. You can always change it under *Advanced → Setup file*, which now lists `.ps1`, `.cmd` and `.bat` alongside `.exe` and `.msi`. Picking a script fills in `powershell.exe -NoProfile -ExecutionPolicy Bypass -File` and finds the matching `Uninstall-` script if there is one.

Two things to keep in mind:

- **The detection script has to be findable from `app.json`.** A bare `Detect-App.ps1` is looked for next to the manifest; a build that writes the manifest and the detection script into a folder *beside* the payload needs `"scriptFile": "..\\intune\\Detect-App.ps1"`, or the script copied in. It is uploaded to Intune as script content, so it does not have to be inside the `.intunewin`. A path that resolves to nothing is now a red checklist item instead of a rule that reads as finished. [Test on this computer](#test-on-this-computer) finds the script the same way, wherever it is kept.
- **Packwright writes `app.json` into the folder it has open.** If a build script generates the manifest somewhere else, the next build will not see the corrections you make here — generate it into the payload folder to begin with.

On the command line the same package needs nothing special: the build takes the setup file from the install command in `app.json` too, and without one a single `Install*.ps1` is auto-detected. Anything else is named explicitly:

```powershell
.\Build-IntuneWinApp.ps1 -SourceFolder "C:\pkg\payload" -SetupFile "Install-App.ps1" -PassThru |
    .\Publish-IntuneWinApp.ps1
```

### Parameters
| Parameter | Description |
|---|---|
| `-Path` | The `.intunewin` file (pipeline from `Build-IntuneWinApp -PassThru`). Left out for an Intune Store app, published from `-ManifestPath` alone, and with `-MetadataOnly`. |
| `-SourceFolder` | The package folder: where `app.json` is found and what the checks look in; set automatically when piping. Given without `-Path`, the folder is built first. With `-MetadataOnly`, nothing is built and the folder is all it needs. Several folders, or a wildcard that finds several, are a batch: see [Several packages in one run](#several-packages-in-one-run--plan-review-publish). |
| `-Batch` | A batch file a review wrote: publishes what it approved and is not published yet, as it was approved. Given alone. |
| `-ManifestPath` | Explicit path to `app.json`. |
| `-TenantId` / `-ClientId` / `-CertificateThumbprint` / `-ClientSecret` | App-only auth overrides; normally read from `.secret`. |
| `-Update` | Create when missing, otherwise upload a new content version to the existing app. Use this from automation. |
| `-AppId` | Update this exact app instead of matching on display name. Implies `-Update`. |
| `-AllowDuplicateName` | Create a second app even though the name is taken. Cannot be combined with `-Update`. |
| `-MetadataOnly` | Change the settings of the app Intune has from `app.json`, without uploading content. See [Changing settings only](#changing-settings-only--metadataonly). |
| `-SignIn` | How the delegated prompt is shown: `Auto` (WAM, default), `Browser` (no WAM — needed without a console window), `DeviceCode`. |

Returns `Action` (`Created`/`Updated`/`MetadataUpdated`), `AppId`, `DisplayName`, `Version`, `ContentVersion`, `TenantId`, a clickable `PortalUrl`, and what the read-back found: `Verified` (`$null` when the app could not be read back) and `Differences`.

---

## Logging
Each build writes `Build-<PackageName>-<yyyyMMdd_HHmmss>.log` in the package output folder.

## Licence

MIT — see [LICENSE](LICENSE). `IntuneWinAppUtil.exe` is Microsoft's [Win32 Content Prep Tool](https://github.com/microsoft/Microsoft-Win32-Content-Prep-Tool) and is not redistributed here; `Build-IntuneWinApp.ps1` downloads it on first use.

## Version history

Five components, versioned separately: **Studio** (`Packwright.ps1` and `Packwright.WinGet.ps1`), **Build** (`Build-IntuneWinApp.ps1`, `New-InstallerPackage.ps1`, and `Packwright.Package.ps1`, which all of them read), **Publish** (`Publish-IntuneWinApp.ps1`), **WinGet** (`New-WinGetPackage.ps1` and the *WinGet runner* scripts it writes) and **Test** (`Test-IntuneWinApp.ps1`). What each version changed is in [CHANGELOG.md](CHANGELOG.md).
