# Packwright — instructions for AI agents

You are in **Packwright**: PowerShell scripts that package a Windows application and publish it to
Microsoft Intune as a Win32 app. A person will usually ask something like *"package 7-Zip and
publish it to Intune"*. This file is the short path to doing that from the command line. The
[README](README.md) has the full picture; read the section this file points to when you need more.

Everything runs in **PowerShell 7 (`pwsh`)**, never Windows PowerShell 5.1. Run the scripts from
this folder (`.\New-InstallerPackage.ps1` …). `Packwright.ps1` is the GUI — do not start it unless
asked; everything below works without it.

## The flow, start to finish

```
1. Get the installer     → the file the person points to, or the vendor's .msi / .exe (or WinGet, below)
2. Make the package      → New-InstallerPackage.ps1: package folder + app.json + icon
3. Detection (.exe only) → Test-IntuneWinApp.ps1 -WriteDetection installs it here and writes the rule
4. Plan the publish      → Publish-IntuneWinApp.ps1 -WhatIf  (builds; reads Intune, changes nothing)
5. Publish               → Publish-IntuneWinApp.ps1          (only after the person says yes)
```

Prefer, in this order:
1. **WinGet** (`New-WinGetPackage.ps1`) when the app is in the WinGet repository or the Microsoft
   Store — it writes the whole folder, detection rule included, and nothing is downloaded by you.
2. **An MSI** — silent switches and detection (product code) come for free.
3. **An .exe** — the silent switches come from the installer type; the detection rule from a test
   install.

### 1. The installer

**The person points to a file** — *"use the installer that's here:"* `\\server\apps\Contoso\setup.msi` —
use that file, as it is. Do not look for a newer one or download another. Give its path to step 2
as it stands, on this computer or on a share: `New-InstallerPackage.ps1` copies it into the
package folder and leaves the original where it is, and reads one on a share from a copy on this
computer.

**The person points to a folder.** One `.msi` or `.exe` in it: use that file. More than one
installer: ask which. A folder that is a package already — PSADT (`Invoke-AppDeployToolkit.exe`),
an install script with the files it installs, or an `app.json` — needs no new package: skip step 2
and build, test or publish that folder as it is (`Publish-IntuneWinApp.ps1 -SourceFolder <folder>
-WhatIf`; README: *Packaging a folder that installs with a script*).

**The person names only the app** — *"package 7-Zip"*: download the installer **from the
vendor's own site** (or the vendor's own GitHub releases) into a folder of its own, not into a
package folder. Say where you got it.

In every case, check the signature where the vendor signs (`Get-AuthenticodeSignature`) and say
what you found. A file the person gave you is theirs to vouch for: an unsigned one is said, not
refused.

### 2. The package folder

```powershell
.\New-InstallerPackage.ps1 -Installer "$HOME\Downloads\7z2606-x64.msi"
```

It does what the studio's wizard does: identifies the installer (MSI, Inno Setup, NSIS, WiX Burn,
InstallShield) and fills in the silent install command, reads the name, publisher and version,
takes the icon out of the installer, creates `<PackageRoot>\<Name> <Version>` (by default
`%USERPROFILE%\IntunePackages`, or what the studio's Settings say), copies the installer in and
writes `app.json`. For an MSI that includes the detection rule and the uninstall command. It prints
what is still missing and the commands that come next, and returns an object with `Folder`,
`Engine`, `Detection`, `Issues` and `NextSteps`.

**Read what it says before going on:**
- **Name, publisher, version.** An installer says what its vendor wrote: Notepad++'s says `8.991`
  for 8.9.9.1 and has an e-mail address as the publisher. Run it again with `-Name`, `-Publisher`,
  `-Version` (and `-Force`, since the folder now holds files) when what it read is not what the
  Company Portal should show. `-Description` adds a description.
- **`Engine: unknown`.** The install command runs the installer without switches. Look up the
  vendor's documented silent switches and give them with `-InstallCommand`.
- **No uninstall command** for an .exe: step 3 usually supplies it.

[app.schema.json](app.schema.json) lists every key `app.json` may have, should you need to change
it by hand. Rules that save a failed deployment:
- The install command must name a file that **is in the folder**; quote file names.
- `minimumWindowsRelease` takes Intune's ids (`1607`, `Windows10_22H2`, `Windows11_22H2`), not `22H2`.
- `architecture` defaults to `x64` (which includes ARM64 devices). Use `x86` / `x64only` / `neutral`
  only when the installer needs it.

### 3. Detection for an .exe — a test install (changes this computer)

An .exe has no product code, so its package comes without a detection rule. Install it here the way
Intune would (as SYSTEM, from a copy, from a 32-bit process) and write the rule from what the
install added to Apps and features:

```powershell
.\Test-IntuneWinApp.ps1 -SourceFolder "$HOME\IntunePackages\Notepad++ 8.9.9.1" -Elevate -WriteDetection
```

- It **really installs the app**: ask first. `-Elevate` shows the person a UAC prompt; they
  answer it, not you.
- **From an agent's shell, `-Elevate` may not get far.** Started from a terminal inside another
  app, the elevated test has stopped with *"Cannot connect to CIM server. The specified process is
  not part of a job."* before installing anything. Then ask the person to start PowerShell 7 as
  administrator from the Start menu and run the same command there, without `-Elevate`, and to
  paste you what it prints. `-WriteDetection` still writes the rule into `app.json`.
- The rule is the app's uninstall key with `DisplayVersion` at least the version installed. A
  silent uninstall command is taken from the same entry when it has one. If it has none, the output
  gives the entry's `UninstallString`: add the vendor's silent switch (NSIS: `/S`) and put it in
  `app.json` as `uninstallCommandLine`.
- When the install added several entries, nothing is written and they are listed: pick the app's
  and write the rule by hand (shape below). When it added none, use a file rule on the program's
  .exe instead.
- Remove the app again afterwards if the person wants: the same command with `-Action Uninstall`.

```json
"detection": {
  "type": "registry",
  "keyPath": "HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Notepad++",
  "valueName": "DisplayVersion", "detectionType": "version", "operator": "greaterThanOrEqual",
  "detectionValue": "8.9.9.1", "check32BitOn64System": false
}
```

The test is optional for an MSI; run it when the person wants to see the install work.

### Building on its own

```powershell
.\Build-IntuneWinApp.ps1 -SourceFolder "$HOME\IntunePackages\7-Zip 26.06 (x64 edition)" -PassThru
```

The setup file is chosen from `app.json`'s install command, else PSADT, a single `.msi` or a single
`Install*.ps1`. `IntuneWinAppUtil.exe` is downloaded from Microsoft on first use (signature
checked). The `.intunewin` and a build log land in `.\Output\<package>\`.

### 4–5. Publish

Publish checks `app.json` and the folder **before anything is created** (a command naming a missing
file, a detection rule that cannot match, a misspelt key, an invalid value) and stops with the
reason. Given `-SourceFolder` alone it builds first, so the build above is folded in.

```powershell
# Plan: what would be created or updated, and which settings change. Touches nothing in Intune.
.\Publish-IntuneWinApp.ps1 -SourceFolder "$HOME\IntunePackages\7-Zip 26.06 (x64 edition)" -SignIn Browser -WhatIf

# Publish (new app), or -Update to upload a new version to the app it was published as
.\Publish-IntuneWinApp.ps1 -SourceFolder "$HOME\IntunePackages\7-Zip 26.06 (x64 edition)" -SignIn Browser
.\Publish-IntuneWinApp.ps1 -SourceFolder "$HOME\IntunePackages\7-Zip 26.06 (x64 edition)" -SignIn Browser -Update
```

- **Use `-SignIn Browser` from an agent's shell.** The default (WAM) needs a console window to
  attach its prompt to; without one the sign-in fails with an empty
  `InteractiveBrowserCredential authentication failed:`. With `-SignIn Browser` the person signs in
  in their browser. A sign-in remembered from earlier is reused without a prompt. With a `.secret`
  file next to the scripts it signs in app-only and asks nothing (README: *Auth*).
- **Never sign in for the person**, and never put credentials on the command line.
- **Publishing creates an app in the person's Intune tenant.** Run `-WhatIf` first, show what it
  says, and publish only when the person has said yes — or asked for the publish in so many words.
- An app with the same name already in Intune stops the run: offer `-Update` (a new version of that
  app, assignments kept) — never `-AllowDuplicateName` unless asked.
- Apps are created **without assignments**. Say so, and give the person the `PortalUrl` it returns.
- After a publish, `app.json` gets an `intune` block that remembers the app id. Leave it there.

### WinGet: the shortest path

```powershell
.\New-WinGetPackage.ps1 -Search notepad -Source winget                  # find the id
.\New-WinGetPackage.ps1 -Id Notepad++.Notepad++ -Source winget          # writes the package folder
.\Publish-IntuneWinApp.ps1 -SourceFolder "<the folder it wrote>" -SignIn Browser -WhatIf
```

Devices then install the app with WinGet. They need the **WinGet runtime** package once
(`.\New-WinGetPackage.ps1 -Runtime`, published and assigned to all devices) — ask whether the
tenant has it. README: *Apps from WinGet*.

## Next release of an app already packaged

Copy the folder to `<App> <new version>`, swap the installer, update `version`, the install command
and any `detectionValue` in `app.json`, then publish with `-Update`. Publish refuses a command
naming the old file and warns about a rule left on the old version. README: *Reusing a package
folder for the next release*.

## Changing Packwright itself

- Keep every `.ps1` **UTF-8 with BOM** and CRLF line endings. Git Bash's `sed -i` turns CRLF into
  LF: edit `.ps1` files with an editor or PowerShell, not with it.
- Run the self-test after a change: `.\Packwright.ps1 -TestLoad` (from `pwsh`, not `pwsh -File`).
- Each component has its own version and its own entry in [CHANGELOG.md](CHANGELOG.md).
- `.secret` holds credentials and is gitignored — never read it out, print it or commit it.
