import Foundation
import AppKit

enum CLI {
    static let usage = """
    Usage: wifiscan [--json | --csv] [--watch [SECONDS]]

      (no options)   Scan once and print a table, strongest signal first
      --json         Print the scan as JSON
      --csv          Print the scan as CSV
      --watch [N]    Rescan every N seconds (default 5) until Ctrl-C
      -h, --help     Show this help

    Network names and BSSIDs need Location Services permission for
    WiFiScanner. If they show as (hidden), open WiFiScanner.app once and
    click Allow, or enable it in System Settings > Privacy & Security >
    Location Services.
    """

    static func run(_ args: [String]) -> Never {
        if args.contains("--help") || args.contains("-h") {
            print(usage)
            exit(0)
        }
        // When build/wifiscan launches us through `open`, macOS treats this as
        // an app that is starting up and gives it a Dock tile that never
        // finishes launching, which can stall the Dock (and window
        // maximizing). Declare ourselves a background-only process instead.
        NSApplication.shared.setActivationPolicy(.prohibited)

        let json = args.contains("--json")
        let csv = args.contains("--csv")
        var watch: Double?
        if let i = args.firstIndex(of: "--watch") {
            watch = (i + 1 < args.count ? Double(args[i + 1]) : nil) ?? 5
            watch = max(watch!, 1)
        }

        ensureLocationPermission(quiet: json || csv)
        setvbuf(stdout, nil, _IOLBF, 0)

        repeat {
            do {
                let nets = try WiFiScanner.scan()
                if watch != nil && !json && !csv {
                    print("\u{1B}[2J\u{1B}[H", terminator: "")   // clear screen
                }
                if json {
                    printJSON(nets)
                } else if csv {
                    printCSV(nets, header: true)
                } else {
                    printTable(nets)
                }
            } catch {
                fputs("error: \(error.localizedDescription)\n", stderr)
                if watch == nil { exit(1) }
            }
            if let w = watch { Thread.sleep(forTimeInterval: w) }
        } while watch != nil
        exit(0)
    }

    // MARK: - Permission

    private static func ensureLocationPermission(quiet: Bool) {
        let auth = LocationAuthorizer()
        if auth.isUndetermined {
            if !quiet { fputs("Requesting Location Services permission (needed to read network names)…\n", stderr) }
            auth.requestIfNeeded()
            let deadline = Date().addingTimeInterval(20)
            while auth.isUndetermined && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.25))
            }
        }
        if !auth.isAuthorized {
            fputs("""
            note: Location Services permission is \(auth.statusText), so macOS hides SSIDs and BSSIDs.
                  Open WiFiScanner.app once and click Allow, or turn it on in
                  System Settings > Privacy & Security > Location Services.

            """, stderr)
        }
    }

    // MARK: - Output

    private static func printTable(_ nets: [WiFiNetwork]) {
        if let c = WiFiScanner.currentConnection(), c.rssi != 0 {
            print("Connected: \(c.ssid ?? "(name hidden)")  \(c.rssi) dBm  noise \(c.noise) dBm  " +
                  "tx \(Int(c.transmitRateMbps)) Mbps  ch \(c.channel) \(c.band) \(c.channelWidthMHz) MHz  \(c.phyMode)")
        }
        let time = Date().formatted(date: .omitted, time: .standard)
        print("\(nets.count) access points found at \(time)\n")

        let cols: [(String, Int, Bool)] = [   // title, width, right-aligned
            ("", 1, false), ("SSID", 28, false), ("BSSID", 17, false), ("RSSI", 8, true),
            ("QUAL", 5, true), ("NOISE", 8, true), ("SNR", 5, true), ("CH", 4, true),
            ("BAND", 7, false), ("WIDTH", 7, false), ("CONGESTION", 12, false), ("SECURITY", 20, false),
        ]
        print(cols.map { pad($0.0, $0.1, $0.2) }.joined(separator: " "))
        print(cols.map { String(repeating: "-", count: $0.1) }.joined(separator: " "))
        for n in nets {
            let cells = [
                n.isCurrent ? "*" : " ",
                n.ssidDisplay,
                n.bssidDisplay,
                "\(n.rssi) dBm",
                "\(n.quality)%",
                n.noiseDisplay,
                n.snr.map(String.init) ?? "—",
                "\(n.channel)",
                n.band,
                n.widthDisplay,
                "\(n.congestion) \(n.congestionLabel)",
                n.security,
            ]
            print(zip(cells, cols).map { pad($0, $1.1, $1.2) }.joined(separator: " "))
        }
        print("\n* = connected network.  CONGESTION: 0 = clear channel, 100 = crowded.")
        printChannelSummary(nets)
    }

    private static func printChannelSummary(_ nets: [WiFiNetwork]) {
        print("\nChannel congestion (higher = busier, ★ = quietest)")
        for band in ["2.4 GHz", "5 GHz", "6 GHz"] where nets.contains(where: { $0.band == band }) {
            let loads = Congestion.survey(nets, band: band)
            let used = Set(nets.filter { $0.band == band }.map(\.channel))
            let shown = loads.filter { band == "2.4 GHz" || used.contains($0.channel) || $0.recommended }
            let cells = shown.map { "\($0.channel):\($0.score)\($0.recommended ? "★" : "")" }
            print("  \(pad(band, 7, false))  " + cells.joined(separator: "  "))
            if let best = loads.filter(\.recommended).min(by: { $0.score < $1.score }) {
                var line = "           quietest: channel \(best.channel) (\(Congestion.label(best.score)))"
                if let cur = nets.first(where: { $0.isCurrent && $0.band == band }) {
                    line += ", you're on \(cur.channel) (\(cur.congestion) \(cur.congestionLabel))"
                }
                print(line)
            }
        }
    }

    private static func printJSON(_ nets: [WiFiNetwork]) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(nets), let s = String(data: data, encoding: .utf8) {
            print(s)
        }
    }

    private static func printCSV(_ nets: [WiFiNetwork], header: Bool) {
        if header {
            print("timestamp,ssid,bssid,rssi_dbm,quality_pct,noise_dbm,snr_db,channel,band,width_mhz,congestion,overlapping,channel_utilization_pct,security,connected")
        }
        let ts = ISO8601DateFormatter().string(from: Date())
        for n in nets {
            let fields: [String] = [
                ts, quote(n.ssid ?? ""), n.bssid ?? "", "\(n.rssi)", "\(n.quality)",
                n.noise.map(String.init) ?? "", n.snr.map(String.init) ?? "",
                "\(n.channel)", n.band, "\(n.channelWidthMHz)", "\(n.congestion)", "\(n.overlapping)",
                n.channelUtilization.map(String.init) ?? "", quote(n.security), n.isCurrent ? "1" : "0",
            ]
            print(fields.joined(separator: ","))
        }
    }

    private static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func pad(_ s: String, _ width: Int, _ right: Bool) -> String {
        var t = s
        if t.count > width { t = String(t.prefix(max(width - 1, 0))) + "…" }
        let fill = String(repeating: " ", count: max(width - t.count, 0))
        return right ? fill + t : t + fill
    }
}
