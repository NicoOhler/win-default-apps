# win-default-apps

Set default apps for many file types at once on Windows 11, without third-party binaries or registry hacks.

Windows 11 protects default apps with a hash, and newer builds use the `UserChoiceLatest` registry key, which some existing tools do not support. This script takes another route: it operates the Settings app through [UI Automation](https://learn.microsoft.com/dotnet/framework/ui-automation/ui-automation-overview), the accessibility API that screen readers use. Windows saves each default itself, and its protection stays on.

There are no screenshots, mouse movements or simulated keystrokes.

## Usage

Needs Windows 11 and Windows PowerShell 5.1, which is built in. Admin rights are not needed.

```powershell
# See which apps Windows offers for a type, and their exact names
.\Set-DefaultApps.ps1 -ListApps .mkv

# Preview a change
.\Set-DefaultApps.ps1 -App 'Media Player' -Extension .mkv, .mp4 -WhatIf

# Apply a whole config
.\Set-DefaultApps.ps1 -ConfigPath .\examples\defaults.json
```

If Windows blocks the script, run it as `powershell -ExecutionPolicy Bypass -File .\Set-DefaultApps.ps1 ...` after reading it.

**Leave the mouse and keyboard alone while it runs.** The app picker is found through keyboard focus.

A config maps app names to file types:

```json
{
  "Media Player": [".mp4", ".mkv"],
  "Visual Studio Code": [".json", ".md"]
}
```

## How it works

For each file type, the script:

1. Skips it if the right app is already the default.
2. Enters it in the search box under Settings > Apps > Default apps, and opens the app picker.
3. Checks that the picker is for that file type, selects the app and presses the confirm button.
4. Asks Windows (`AssocQueryString`) which app now opens the type, and stops if it is the wrong one.

Before the first change, the previous defaults are saved to a CSV file in Documents (`-BackupPath` changes this). It is a record to consult; there is no automatic restore.

## Limitations

- It depends on the layout of the Settings app, so a Windows update can break it.
- Tested on one PC: Windows 11 Home, build 26300, English. Other languages may work, because elements are mostly found by ID, but this is untested.
- PowerShell 7 is untested.
- Web links (`http`, `https`) are not supported. `.pdf` and `.html` are untested.
- It can only choose apps that the Windows picker lists, and cannot clear a default.
- If the picker shows one name and Windows reports another for the same app, the check fails even though the change was made.

## License

MIT
