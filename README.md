# Wi-Fi Scanner for macOS

![Wi-Fi Scanner running on macOS, showing the network table, channel congestion chart and signal history](docs/screenshot.png)

A small native macOS app (plus a command-line mode) that scans every Wi-Fi access point in range and shows, for each one:

| Field | What it means |
|---|---|
| SSID | Network name (`(hidden)` for networks that don't broadcast it) |
| BSSID | MAC address of the individual access point / radio |
| Signal (RSSI) | Received signal strength in dBm, plus a 0–100 % quality score |
| Noise | Background noise on that channel in dBm (when the driver reports it) |
| SNR | Signal-to-noise ratio in dB (higher is better; 25 dB+ is good) |
| Channel / Band / Width | e.g. channel 36, 5 GHz, 80 MHz |
| Security | Open, WEP, WPA/WPA2/WPA3 Personal or Enterprise |
| Country, beacon interval | Shown in the detail panel |
| Congestion | 0–100 score for how busy that network's channel is (see below) |

The app refreshes automatically (every 3, 5, 10 or 30 s), marks the network you're connected to, lets you sort by any column, filter by band or by name, and shows a live signal-strength graph for whichever access point you select. The header shows your current connection: signal, noise, SNR, transmit rate, channel and Wi-Fi generation (Wi-Fi 4/5/6/7).

It uses Apple's **CoreWLAN** framework. The old `airport -s` command that most online guides use was removed in macOS 14.4, so this doesn't depend on it.

## Requirements

- macOS 13 (Ventura) or later, Apple silicon or Intel
- Xcode **or** just the Xcode Command Line Tools. If you don't have either, run:

  ```sh
  xcode-select --install
  ```

## Build and run

```sh
cd wifi-scanner
bash build.sh
open build/WiFiScanner.app
```

On first launch macOS asks **"Wi-Fi Scanner would like to use your current location"**. Click **Allow**. This is required: since macOS 14 (Sonoma), Apple hides network names and BSSIDs from any app without Location Services permission. The app never reads or stores your actual location.

If you clicked "Don't Allow", or no prompt appeared, open **System Settings → Privacy & Security → Location Services**, make sure Location Services is on, and switch on **WiFiScanner**. The orange banner in the app has a button that takes you there. Without permission the app still works, but names show as `(hidden)` and BSSIDs as `—`.

Optionally drag `build/WiFiScanner.app` into your Applications folder.

## Command-line mode

The build also creates `build/wifiscan`, a wrapper that runs the same binary in terminal mode:

```sh
./build/wifiscan                 # one scan, printed as a table
./build/wifiscan --watch 2       # live table, rescans every 2 s (Ctrl-C to stop)
./build/wifiscan --json          # JSON, for scripts
./build/wifiscan --csv           # CSV
./build/wifiscan --csv --watch 5 >> log.csv   # log signal levels over time
```

Example output:

```
Connected: HomeNet  -48 dBm  noise -92 dBm  tx 866 Mbps  ch 36 5 GHz 80 MHz  802.11ax (Wi-Fi 6)
14 access points found at 4:41:07 PM

  SSID                         BSSID                 RSSI  QUAL    NOISE   SNR   CH BAND    WIDTH   SECURITY
- ---------------------------- ----------------- -------- ----- -------- ----- ---- ------- ------- --------------------
* HomeNet                      a4:2b:b0:12:34:56  -48 dBm  100%  -92 dBm    44   36 5 GHz   80 MHz  WPA2/WPA3 Personal
  HomeNet                      a4:2b:b0:12:34:55  -51 dBm   98%  -95 dBm    44    6 2.4 GHz 20 MHz  WPA2/WPA3 Personal
  ...
```

Run the CLI through `build/wifiscan`, not by calling the binary directly. macOS treats anything started from Terminal as Terminal itself, which can't get Location permission, so the wrapper launches the tool through the app instead and the app's permission applies. Grant it by opening the app once and clicking Allow. To use `wifiscan` from anywhere, symlink it:

```sh
sudo ln -sf "$PWD/build/wifiscan" /usr/local/bin/wifiscan
```

## Reading the numbers

| RSSI | Quality | Rating |
|---|---|---|
| -50 dBm or better | 100 % | Excellent |
| -50 to -60 | 80–100 % | Good |
| -60 to -70 | 60–80 % | Fair, fine for browsing/streaming |
| -70 to -80 | 40–60 % | Weak, expect slowdowns |
| below -80 | < 40 % | Very weak / unreliable |

Quality % is the common approximation `2 × (RSSI + 100)`, clamped to 0–100.

## Channel congestion

Every network gets a **congestion score** from 0 (clear) to 100 (crowded) for the channel it's on:

| Score | Label |
|---|---|
| 0–19 | Clear |
| 20–39 | Light |
| 40–59 | Moderate |
| 60–79 | Busy |
| 80–100 | Crowded |

How it's worked out: macOS doesn't let apps measure real airtime, so the score is based on what a scan can see. Every other access point whose channel overlaps this one adds to the score, weighted by how loudly it's heard (a neighbour at -50 dBm counts fully, one at -95 dBm barely counts) and by how much of the channel it overlaps. Roughly, one strong neighbour on the same channel gives about 33, two about 55, and four about 80. Several networks broadcast by the same router (for example a main and a guest network) don't count against each other. On 2.4 GHz, channels closer than 5 apart overlap, which is why only 1, 6 and 11 are truly separate.

Some routers (many mesh systems, ISP boxes and office access points) broadcast their own measured channel load. When one does, that measurement is blended into its score and shown in the detail panel as **Measured load**, along with its number of connected clients.

The **Channels** panel (toggle it in the toolbar) charts every channel in a band and marks the quietest ones with ★. It's useful for choosing a channel in your router's settings. The terminal mode prints the same summary under the table, and `--json`/`--csv` include `congestion`, `overlapping` and `channel_utilization_pct`.

## Troubleshooting

- **Names show as `(hidden)` for every network:** Location permission isn't granted. See "Build and run" above.
- **After rebuilding, the permission prompt appears again:** the app is ad-hoc signed, so each rebuild looks like a new app to macOS. Allow it again (and you can remove old duplicate entries in Location Services).
- **"Wi-Fi is turned off":** turn Wi-Fi on; scanning needs the radio, but you don't need to be connected to anything.
- **Scans occasionally fail or return fewer networks:** macOS throttles very frequent scans. Use a 5 s interval or longer.
- **Noise shows `—`:** some chipsets report noise only for the network you're connected to.

## Project layout

```
build.sh                    builds the .app bundle and the CLI wrapper
Resources/Info.plist        app metadata, including the Location usage text
Sources/App.swift           entry point: window app, or CLI when given --cli/--json/--csv/--watch
Sources/WiFiScanner.swift   CoreWLAN scanning and data model
Sources/Congestion.swift    channel congestion scoring and channel survey
Sources/LocationAuthorizer.swift   Location Services permission handling
Sources/ScannerModel.swift  auto-refresh and signal history for the UI
Sources/ContentView.swift   SwiftUI window: table, connection header, detail graph
Sources/CLI.swift           terminal output (table, JSON, CSV, watch)
```
