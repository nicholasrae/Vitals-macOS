# Vitals

**A macOS menu bar monitor that fits two live readings in one item.** Pin CPU and memory, watch network traffic, or keep an eye on temperature and battery. Click the readings to see all available modules, then select a row for details.

<p align="center">
  <img src="Docs/Images/overview.png" width="44%" align="top" alt="Vitals Overview with eight readings and recent trends">
  <img src="Docs/Images/cpu.png" width="44%" align="top" alt="CPU history, per-core activity and the five busiest processes">
</p>

*Overview and CPU detail with sample data. Controls use the fallback appearance in these previews.*

**Source beta** · macOS 14 or later · Swift and SwiftUI · [MIT license](LICENSE) · No external packages

## Try it

Install Xcode with its command-line tools. The package uses Swift 5.9 or newer. Xcode 26 or newer enables the Liquid Glass controls on supported versions of macOS.

```sh
git clone https://github.com/nicholasrae/Vitals-macOS.git
cd Vitals-macOS
swift run Vitals
```

Look for the readings in the menu bar. Vitals has no Dock icon. Open **Settings → Menu Bar** to choose two readings or give each module its own item. Toggle the optional notch panel under **Settings → Island**. Displays without a notch get a small handle at the top center.

For a local app bundle, run `./Scripts/bundle.sh` and open `build/Vitals.app`. To install or update your copy in Applications, run `./Scripts/install.sh` as your usual user. Quit any development copy first. The installer checks the app identity and signature before replacement. These are local, ad hoc signed builds. This beta ships as source code.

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

Available modules depend on the hardware. Your pins return when a missing module becomes available again. A dash means the reading is unavailable or still sampling. Transfer rates use separate counters for each interface and drive. Session totals reset when Vitals restarts.

Change the refresh interval from 1 to 10 seconds in **Settings → General**. Vitals only requests process lists while CPU or Memory details are visible. The interface supports VoiceOver and Reduce Motion.

## Privacy

Vitals processes readings on your Mac. It has no account, telemetry, analytics or advertising. It keeps recent samples in memory and stores preferences locally. Opening the optional support link takes you to Ko-fi in your browser.

Screenshots can show local IP addresses, running apps, volume names and Bluetooth devices. Redact them before sharing. See [reporting an issue](CONTRIBUTING.md) or [reporting a security concern](SECURITY.md).

## Fan control is experimental

**Monitoring needs no privileged helper.** Leave fans on **Automatic** for macOS to manage cooling. Manual speeds and custom curves can increase temperatures under load.

On supported Macs the bundled app offers an optional helper. Installing it requires administrator approval and lets **any account on this Mac** change fan speeds within hardware limits. Avoid installing it on shared Macs. The app installer does not install this helper.

- **Manual** holds a target speed for each controllable fan.
- **Curve** follows CPU, GPU or the hottest sensor. Choose the temperature range in **Settings → Sensors**.
- Vitals requests automatic control on quit or sleep. A separate process watches for unexpected exits. A curve releases fans when its source or a required fan disappears, or after 15 seconds without a sample. A failed reset shows **Retry Automatic**.

Physical testing so far covers one Apple silicon MacBook Pro. Other models may report different sensor names or lack readings. Treat voltage labels as provisional. Sleep and wake notifications have been tested with real fan hardware. A full physical sleep cycle remains unverified.

## Uninstall

1. If you installed the fan helper, choose **Automatic**, then **Settings → Sensors → Remove…** and approve the macOS prompt. Removing only the app leaves the helper installed.
2. Turn off **Open at login** under **Settings → General**, quit Vitals, and move Vitals.app to the Trash.

## Contribute

Run `swift test` to exercise the readers, menu layout and controller logic with fixtures. Tests do not change fan speeds. The [contribution guide](CONTRIBUTING.md) covers hardware reports, local checks and the source layout.

## Support

Vitals is free. If you enjoy it, [buy the creator a coffee on Ko-fi](https://ko-fi.com/D1D21UUWPE). Tips support the creator personally and unlock no features.
