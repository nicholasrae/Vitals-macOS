# Contributing to Vitals

Hardware reports are especially useful. You can help by checking which readings appear on your Mac with fan control left on Automatic.

## Report a problem

Search existing issues first. Include the macOS version, Mac model family and chip, the affected module, what you did and what you expected. For layout issues, include the display scale and whether you use one combined item or separate items.

Use fictional device and volume names in examples. Omit serial numbers, account names, file paths, network addresses, raw system reports and unedited crash logs. Crop or redact screenshots. Send security concerns through the [private reporting process](SECURITY.md).

## Make a change

1. Fork the project and create a branch for one change.
2. Run `swift test` and `swift test -c release` on macOS. Also run `swift test -Xswiftc -DMONITORING_ONLY` to cover the read-only variant. Verify local packaging with `./Scripts/bundle.sh` and `./Scripts/bundle.sh --monitoring-only`. Neither command installs the app.
3. Add a regression test for a bug or a small example for a behavior change. For interface changes, check the combined and separate menu layouts. Include a switch from a tall module back to Overview.
4. Describe the change, checks you ran, and hardware or macOS versions you could not test.

Test fan behavior through the recording helper and simulated sensor updates. Tests must never install the helper, change hardware controls, or require administrator access. Keep raw hardware dumps, build products and local signing files out of commits.

## Where to look

| Path | Responsibility |
|---|---|
| `Sources/Vitals/Readers` | Hardware sampling and parsing |
| `Sources/Vitals/Monitor.swift` | Sampling cadence and recent readings |
| `Sources/Vitals/Views` | Menu panels, settings and charts |
| `Sources/Vitals/Island` | Notch panel and display handling |
| `Sources/SMCKit` | System Management Controller access |
| `Sources/VitalsFanHelper` | Optional privileged fan commands |
| `Tests/VitalsTests` | Fixtures and regression tests |

The project uses the [MIT license](LICENSE). Please contribute only code and assets you have the right to share under those terms.
