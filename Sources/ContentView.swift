import SwiftUI
import AppKit

final class ViewState: ObservableObject {
    @Published var sortOrder = [KeyPathComparator(\WiFiNetwork.rssi, order: .reverse)]
    @Published var selection: WiFiNetwork.ID?
    @Published var search = ""
    @Published var bandFilter = "All"
    @Published var showChannels = true
    @Published var chartBandOverride: String?
}

struct ContentView: View {
    @StateObject private var model = ScannerModel()
    @StateObject private var location = LocationAuthorizer()

    // Window state lives in an ObservableObject rather than @State: on recent
    // SDKs @State is a macro whose plugin ships only with full Xcode, so it
    // fails to build with just the Command Line Tools.
    @StateObject private var ui = ViewState()

    private let bands = ["All", "2.4 GHz", "5 GHz", "6 GHz"]

    private var rows: [WiFiNetwork] {
        model.networks
            .filter { ui.bandFilter == "All" || $0.band == ui.bandFilter }
            .filter {
                ui.search.isEmpty
                    || $0.ssidDisplay.localizedCaseInsensitiveContains(ui.search)
                    || $0.bssidDisplay.localizedCaseInsensitiveContains(ui.search)
                    || $0.security.localizedCaseInsensitiveContains(ui.search)
            }
            .sorted(using: ui.sortOrder)
    }

    /// Band shown in the channel chart: the filtered band, else the band of
    /// the selected or connected network.
    private var chartBand: String {
        if ui.bandFilter != "All" { return ui.bandFilter }
        if let b = selected?.band, b != "?" { return b }
        if let b = model.connection?.band, b != "?" { return b }
        return "2.4 GHz"
    }

    private var selected: WiFiNetwork? {
        guard let selection = ui.selection else { return nil }
        return model.networks.first { $0.id == selection }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !location.isAuthorized {
                LocationBanner(location: location)
                Divider()
            }
            ConnectionHeader(info: model.connection)
            Divider()
            table
            if ui.showChannels {
                Divider()
                ChannelPanel(networks: model.networks, preferredBand: chartBand, ui: ui)
            }
            if let net = selected {
                Divider()
                DetailPanel(network: net, history: model.history[net.id] ?? [])
            }
            Divider()
            statusBar
        }
        .searchable(text: $ui.search, prompt: "Filter by name, BSSID or security")
        .toolbar { toolbar }
        .onAppear {
            location.requestIfNeeded()
            model.start()
        }
        .onChange(of: location.status) { _ in
            model.scan()
        }
    }

    // MARK: - Table

    private var table: some View {
        Table(rows, selection: $ui.selection, sortOrder: $ui.sortOrder) {
            TableColumn("Network (SSID)", value: \.ssidDisplay) { n in
                HStack(spacing: 6) {
                    if n.isCurrent {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .help("Connected")
                    }
                    Text(n.ssidDisplay)
                        .foregroundStyle(n.ssid == nil ? Color.secondary : Color.primary)
                        .fontWeight(n.isCurrent ? .semibold : .regular)
                }
            }
            .width(min: 140, ideal: 200)

            TableColumn("BSSID", value: \.bssidDisplay) { n in
                Text(n.bssidDisplay).font(.system(.body, design: .monospaced))
            }
            .width(min: 120, ideal: 150)

            TableColumn("Signal", value: \.rssi) { n in
                SignalCell(network: n)
            }
            .width(min: 170, ideal: 200)

            TableColumn("Noise", value: \.noiseSortKey) { n in
                Text(n.noiseDisplay).monospacedDigit()
            }
            .width(min: 60, ideal: 70)

            TableColumn("SNR", value: \.snrSortKey) { n in
                Text(n.snrDisplay).monospacedDigit()
            }
            .width(min: 50, ideal: 60)

            TableColumn("Ch", value: \.channel) { n in
                Text("\(n.channel)").monospacedDigit()
            }
            .width(min: 34, ideal: 40)

            TableColumn("Band", value: \.band) { n in
                Text(n.band)
            }
            .width(min: 55, ideal: 65)

            TableColumn("Width", value: \.channelWidthMHz) { n in
                Text(n.widthDisplay).monospacedDigit()
            }
            .width(min: 55, ideal: 65)

            TableColumn("Congestion", value: \.congestion) { n in
                CongestionBadge(score: n.congestion)
                    .help("\(n.overlapping) other access point(s) overlap this channel")
            }
            .width(min: 100, ideal: 115)

            TableColumn("Security", value: \.security) { n in
                HStack(spacing: 4) {
                    Image(systemName: n.security == "Open" ? "lock.open" : "lock.fill")
                        .foregroundStyle(n.security == "Open" ? Color.orange : Color.secondary)
                    Text(n.security)
                }
            }
            .width(min: 110, ideal: 150)
        }
    }

    // MARK: - Toolbar & status

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Toggle(isOn: $ui.showChannels) {
                Label("Channels", systemImage: "chart.bar.xaxis")
            }
            .help("Show how busy each channel is")

            Picker("Band", selection: $ui.bandFilter) {
                ForEach(bands, id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
            .help("Show only one band")

            Toggle(isOn: $model.autoRefresh) {
                Label("Auto-refresh", systemImage: "arrow.triangle.2.circlepath")
            }
            .help("Rescan automatically")

            Picker("Every", selection: $model.interval) {
                Text("3 s").tag(3.0)
                Text("5 s").tag(5.0)
                Text("10 s").tag(10.0)
                Text("30 s").tag(30.0)
            }
            .disabled(!model.autoRefresh)
            .help("Refresh interval")

            Button {
                model.scan()
            } label: {
                Label("Scan now", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r")
            .disabled(model.isScanning)
            .help("Scan now (⌘R)")
        }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            Text("\(rows.count) of \(model.networks.count) access points")
            if let t = model.lastScan {
                Text("Last scan \(t.formatted(date: .omitted, time: .standard))")
            }
            if model.isScanning {
                ProgressView().controlSize(.small)
                Text("Scanning…")
            }
            Spacer()
            if let err = model.lastError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

// MARK: - Cells and panels

func signalColor(_ rssi: Int) -> Color {
    switch rssi {
    case (-60)...: return .green
    case (-70)...: return .yellow
    case (-80)...: return .orange
    default: return .red
    }
}

struct SignalBars: View {
    let quality: Int
    let color: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(quality > i * 25 ? color : Color.secondary.opacity(0.25))
                    .frame(width: 4, height: CGFloat(5 + i * 3))
            }
        }
        .frame(height: 14, alignment: .bottom)
    }
}

struct SignalCell: View {
    let network: WiFiNetwork

    var body: some View {
        HStack(spacing: 8) {
            SignalBars(quality: network.quality, color: signalColor(network.rssi))
            Text("\(network.rssi) dBm")
                .monospacedDigit()
                .frame(width: 62, alignment: .trailing)
            Text("\(network.quality)%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
        .help(network.signalRating)
    }
}

func congestionColor(_ score: Int) -> Color {
    switch score {
    case ..<20: return .green
    case ..<40: return Color(red: 0.55, green: 0.78, blue: 0.2)
    case ..<60: return .yellow
    case ..<80: return .orange
    default: return .red
    }
}

struct CongestionBadge: View {
    let score: Int

    var body: some View {
        HStack(spacing: 6) {
            Text("\(score)")
                .monospacedDigit()
                .font(.callout.weight(.semibold))
                .frame(width: 30)
                .padding(.vertical, 1)
                .background(congestionColor(score).opacity(0.3), in: RoundedRectangle(cornerRadius: 4))
            Text(Congestion.label(score))
        }
    }
}

/// Bar chart of how busy every channel in one band is, with the quietest
/// channels marked.
struct ChannelPanel: View {
    let networks: [WiFiNetwork]
    let preferredBand: String

    @ObservedObject var ui: ViewState

    private var band: String { ui.chartBandOverride ?? preferredBand }

    var body: some View {
        let loads = Congestion.survey(networks, band: band)
        let best = loads.filter(\.recommended).min { $0.score < $1.score }
        let current = networks.first(where: \.isCurrent)

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Channel congestion").font(.headline)
                Picker("", selection: Binding(get: { band }, set: { ui.chartBandOverride = $0 })) {
                    Text("2.4 GHz").tag("2.4 GHz")
                    Text("5 GHz").tag("5 GHz")
                    Text("6 GHz").tag("6 GHz")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                Spacer()
                if let best {
                    Text("Quietest: channel \(best.channel) (\(best.score), \(Congestion.label(best.score)))")
                        .font(.callout)
                }
                if let current, current.band == band {
                    Text("· You're on \(current.channel) (\(current.congestion), \(current.congestionLabel))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(loads) { load in
                    ChannelBar(load: load, isCurrent: current?.band == band && current?.channel == load.channel)
                }
            }
            .frame(height: 96)
            if band == "2.4 GHz" {
                Text("On 2.4 GHz only channels 1, 6 and 11 don't overlap each other, so only those are recommended.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .onChange(of: preferredBand) { _ in ui.chartBandOverride = nil }
    }
}

struct ChannelBar: View {
    let load: ChannelLoad
    let isCurrent: Bool

    var body: some View {
        VStack(spacing: 2) {
            Text(load.recommended ? "★" : " ")
                .font(.system(size: 9))
                .foregroundStyle(.green)
            GeometryReader { geo in
                VStack {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(congestionColor(load.score))
                        .frame(height: max(2, geo.size.height * CGFloat(load.score) / 100))
                }
            }
            Text("\(load.channel)")
                .font(.system(size: 9, weight: isCurrent ? .bold : .regular))
                .monospacedDigit()
                .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
        }
        .frame(maxWidth: 36)
        .help("Channel \(load.channel): \(load.score) (\(Congestion.label(load.score))), \(load.networkCount) access point(s) overlapping")
    }
}

struct LocationBanner: View {
    @ObservedObject var location: LocationAuthorizer

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "location.slash.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Location access is \(location.statusText)")
                    .font(.headline)
                Text("macOS hides network names (SSID) and BSSIDs from apps without Location Services permission. Signal, channel and security still work.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if location.isUndetermined {
                Button("Allow…") { location.requestIfNeeded() }
            }
            Button("Open Settings") {
                NSWorkspace.shared.open(LocationAuthorizer.settingsURL)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.12))
    }
}

struct ConnectionHeader: View {
    let info: ConnectionInfo?

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: "wifi")
                .font(.title2)
                .foregroundStyle((info?.rssi ?? 0) != 0 ? Color.accentColor : Color.secondary)
            if let info, info.rssi != 0 {
                stat("Connected to", info.ssid ?? "(name hidden)")
                stat("Signal", "\(info.rssi) dBm (\(WiFiScanner.quality(fromRSSI: info.rssi))%)")
                stat("Noise", "\(info.noise) dBm")
                stat("SNR", "\(info.rssi - info.noise) dB")
                stat("Tx rate", "\(Int(info.transmitRateMbps)) Mbps")
                stat("Channel", "\(info.channel) · \(info.band) · \(info.channelWidthMHz) MHz")
                stat("Mode", info.phyMode)
            } else if let info {
                stat("Interface", info.interfaceName)
                Text("Not connected to a network").foregroundStyle(.secondary)
            } else {
                Text("Wi-Fi is off or unavailable").foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.callout).monospacedDigit()
        }
    }
}

struct DetailPanel: View {
    let network: WiFiNetwork
    let history: [Int]

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(network.ssidDisplay).font(.headline)
                row("BSSID", network.bssidDisplay)
                row("Signal", "\(network.rssi) dBm · \(network.quality)% · \(network.signalRating)")
                row("Noise / SNR", "\(network.noiseDisplay) / \(network.snrDisplay)")
                row("Channel", "\(network.channel) (\(network.band), \(network.widthDisplay))")
                row("Congestion", "\(network.congestion) · \(network.congestionLabel) · \(network.overlapping) overlapping")
                row("Measured load", network.utilizationDisplay)
                row("Security", network.security)
                row("Country", network.countryCode ?? "—")
                row("Beacon interval", "\(network.beaconIntervalTU) TU")
            }
            .frame(width: 330, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Signal history").font(.headline)
                    Spacer()
                    if let lo = history.min(), let hi = history.max() {
                        Text("min \(lo) · max \(hi) dBm · \(history.count) samples")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Sparkline(values: history, color: signalColor(network.rssi))
                    .frame(height: 110)
                    .background(Color.secondary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(12)
        .frame(height: 200)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
            Text(value).textSelection(.enabled)
        }
        .font(.callout)
    }
}

/// RSSI over time, on a fixed -100…-20 dBm scale with guide lines every 20 dB.
struct Sparkline: View {
    let values: [Int]
    let color: Color

    private let lo = -100.0
    private let hi = -20.0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let y = { (v: Double) -> CGFloat in
                h - CGFloat((min(max(v, lo), hi) - lo) / (hi - lo)) * h
            }
            ZStack(alignment: .topLeading) {
                ForEach([-40, -60, -80], id: \.self) { level in
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: y(Double(level))))
                        p.addLine(to: CGPoint(x: w, y: y(Double(level))))
                    }
                    .stroke(Color.secondary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    Text("\(level)")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .position(x: 14, y: y(Double(level)) - 7)
                }
                if values.count > 1 {
                    let step = w / CGFloat(ScannerModel.historyLength - 1)
                    let start = w - step * CGFloat(values.count - 1)
                    Path { p in
                        for (i, v) in values.enumerated() {
                            let pt = CGPoint(x: start + step * CGFloat(i), y: y(Double(v)))
                            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                        }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                } else {
                    Text("Collecting samples…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}
