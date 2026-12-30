# Vitals

**A macOS menu bar monitor that fits two live readings in one item.** Pin CPU and memory, watch network traffic, or keep an eye on temperature and battery. Click the readings to see all available modules, then select a row for details.

**[Download Vitals Monitor for Mac · beta 4](https://github.com/nicholasrae/Vitals-macOS/releases/download/v1.0.0-beta.4/Vitals-1.0.0-beta.4-arm64.dmg)** · Apple silicon · macOS 14 or later · [Release notes and checksum](https://github.com/nicholasrae/Vitals-macOS/releases/tag/v1.0.0-beta.4)

<p align="center">
  <img src="Docs/Images/overview.png" width="44%" align="top" alt="Vitals Overview with eight readings and recent trends">
  <img src="Docs/Images/cpu.png" width="44%" align="top" alt="CPU history, per-core activity and the five busiest processes">
</p>

*Overview and CPU detail with sample data. Controls use the fallback appearance in these previews.*

Built with Swift and SwiftUI · [MIT license](LICENSE) · No external packages

## Try it

### Install Vitals Monitor

Open the DMG, drag **Vitals Monitor** to Applications, eject the disk and open the app from Applications. A small window with Settings and Quit opens, and your readings appear in the menu bar. The app has no Dock icon. If you can’t see the readings, the menu bar may be full. Quit another menu bar app to make room, or open Vitals Monitor again to get the window back. No Xcode or privileged helper is needed.

The app is signed with Developer ID and notarized by Apple. It displays fan speeds on supported Macs and leaves cooling to macOS. The disk image has a [published SHA-256 checksum](https://github.com/nicholasrae/Vitals-macOS/releases/tag/v1.0.0-beta.4). The signature and notarization ticket apply to the enclosed app.

**Switching from the source build?** Vitals Monitor has its own settings and installs alongside Vitals. If you previously installed the fan helper, use the original Vitals app to select **Automatic**, confirm the reset and remove the helper in **Settings → Sensors** before retiring that copy. Turn off **Open at login** in the old app and quit it to avoid duplicate menu items. Vitals Monitor cannot manage an existing helper.

### Build from source

Install Xcode with its command-line tools. The package uses Swift 5.9 or newer. Xcode 26 or newer enables the Liquid Glass controls on supported versions of macOS.

```sh
git clone https://github.com/nicholasrae/Vitals-macOS.git
cd Vitals-macOS
swift run Vitals
```

Open **Settings → Menu Bar** to choose two readings or give each module its own item. Toggle the optional notch panel under **Settings → Island**. Displays without a notch get a small handle at the top center.

Choose one local build. Both scripts use ad hoc signing for development.

- `./Scripts/bundle.sh --monitoring-only` builds `build/Vitals Monitor.app` with fan controls and SMC writes compiled out. This is the variant used for the download.
- `./Scripts/bundle.sh` builds `build/Vitals.app` with the experimental fan helper available. To install this version in Applications, quit any development copy and run `./Scripts/install.sh` as your usual user. It checks the app identity and signature before replacement.

### What’s new in beta 4

- Click the combined menu item to see a short observation above the familiar rows. Expand it to see the evidence and open the relevant reading. Click the grid icon to return to Overview. Pressing Escape from Memory closes the popover. Memory pressure comes from macOS. High memory use alone does not trigger a pressure warning.
- Overview compares up to five minutes of recent samples on this Mac. Missing readings, a change of sensor or device, and sleep break the affected comparison. A process list collected now cannot explain an earlier spike.
- **Developer View** is off by default. In **Settings → Menu Bar**, choose **One combined item** and turn on **Show Developer View**. Open the terminal tab to rank recognized tools by recent CPU or resident memory. Expand a group to check which executable names matched. The view cannot determine which job, project or user request a tool is running.
- Select **Don’t show again** to start quietly in the menu bar. Opening the app again while it’s running takes you straight to Settings. To bring the window back, turn on **Settings → General → Show welcome window**.
- The welcome window can join a full-screen Space. The notch panel follows display changes and uses full names and temperature units for VoiceOver.
- Each fast reading updates independently. If one stops updating for 15 seconds, Vitals marks it out of date on the next refresh. Menu labels show a dash until a fresh sample arrives. Disk capacity is checked separately from transfer rates.
- With Bluetooth enabled, Vitals checks for devices once at startup and refreshes the report when Bluetooth appears in the menu bar, Overview or its detail view. Turning off the module stops further checks.

## What you can see

| Module | Details |
|---|---|
| CPU | History, load by core, uptime, load averages and top processes |
| GPU | Utilization, renderer and tiler activity, memory and temperature |
| Memory | App, wired and compressed memory, swap, pressure and top processes |
| Disk | Volume capacity, free space, read and write rates |
| Network | Uploads, downloads, peaks, session totals, interface and local address |
| Battery | Charge, estimated time, health, cycle count and power |
| Sensors | Temperature groups, fan speeds, power and voltage |
| Bluetooth | Connected devices, battery levels and paired devices |

Available modules depend on the hardware. Your pins return when a missing module becomes available again. A dash means the reading is unavailable or still sampling. Transfer rates use separate counters for each interface and drive. Disk rates measure local drives. A mounted disk image counts only through its backing drive, so traffic from a network-hosted image appears under Network. Session totals reset when Vitals restarts.

Change the refresh interval from 1 to 10 seconds in **Settings → General**. Vitals requests process lists only while CPU, Memory or Developer details are visible. For a process, 100% CPU represents one core. The main CPU percentage covers all cores. Summing resident memory can count shared pages more than once. The interface supports VoiceOver and Reduce Motion.

## Privacy

Vitals processes readings on your Mac. It has no account, telemetry, analytics or advertising. It keeps recent samples in memory and stores preferences locally. Developer View groups executable names only while the tab is visible. It does not inspect command arguments, prompts or project files. Opening the optional support link takes you to Ko-fi in your browser.

Screenshots can show local IP addresses, running apps, volume names and Bluetooth devices. Redact them before sharing. See [reporting an issue](CONTRIBUTING.md) or [reporting a security concern](SECURITY.md).

## Fan control is experimental

**Fan control is available only in the full source build.** Leave fans on **Automatic** for macOS to manage cooling. Manual speeds and custom curves can increase temperatures under load.

On supported Macs the bundled app offers an optional helper. Installing it requires administrator approval and lets **any account on this Mac** change fan speeds within hardware limits. Avoid installing it on shared Macs. The app installer does not install this helper.

Use a trusted source checkout and build with `./Scripts/bundle.sh`. The full app checks the helper against a digest embedded in the executable, including a second check on the staged copy during installation. This cannot protect against replacement of the entire app. If you already have a different helper installed, choose **Automatic** and use **Settings → Sensors → Update…** to get the bundled crash recovery changes. Older helpers keep their original behavior until updated. Manual and Curve require the matching helper.

- **Manual** holds a target speed for each controllable fan.
- **Curve** follows CPU, GPU or the hottest sensor. Choose the temperature range in **Settings → Sensors**.
- Vitals requests automatic control on quit or sleep. A separate process watches for unexpected exits. Manual and Curve request a reset when a required fan disappears or readings stop for 15 seconds. A curve also requires its temperature source. Manual waits for a fresh, complete fan reading before resuming after wake. Recovery retries a failed reset up to twice. If the app cannot confirm a reset, it shows **Retry Automatic**.

The latest recovery changes have only been exercised with simulated fan hardware. Earlier physical testing covered one Apple silicon MacBook Pro. Other models may report different sensor names or lack readings. Voltage labels and the Memory temperature group are provisional across models. Sleep and wake notifications have been tested with real fan hardware. A full physical sleep cycle remains unverified.

## Uninstall

For the download, turn off **Open at login**, quit Vitals Monitor and move Vitals Monitor.app to the Trash.

For the full source build, follow these steps.

1. If you installed the fan helper, choose **Automatic**, then **Settings → Sensors → Remove…** and approve the macOS prompt. Removing only the app leaves the helper installed.
2. Turn off **Open at login** under **Settings → General**, quit Vitals, and move Vitals.app to the Trash.

## Contribute

Run `swift test` to exercise the readers, menu layout and controller logic with fixtures. Tests do not change fan speeds. The [contribution guide](CONTRIBUTING.md) covers hardware reports, local checks and the source layout.

## Support

Vitals is free. If you enjoy it, [buy the creator a coffee on Ko-fi](https://ko-fi.com/D1D21UUWPE). Tips support the creator personally and unlock no features.
