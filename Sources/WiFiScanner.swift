import Foundation
import CoreWLAN

/// One access point (BSSID) seen in a scan.
struct WiFiNetwork: Identifiable, Hashable, Codable {
    let id: String
    let ssid: String?
    let bssid: String?
    let rssi: Int            // dBm, e.g. -55
    let noise: Int?          // dBm, nil when the driver does not report it
    let snr: Int?            // dB (rssi - noise)
    let quality: Int         // 0...100 %, derived from RSSI
    let channel: Int
    let band: String         // "2.4 GHz", "5 GHz", "6 GHz" or "?"
    let channelWidthMHz: Int // 20, 40, 80, 160 or 0 when unknown
    let security: String
    let countryCode: String?
    let beaconIntervalTU: Int
    let isCurrent: Bool
    var stationCount: Int? = nil        // clients connected, if the AP reports it
    var channelUtilization: Int? = nil  // % airtime busy, if the AP reports it
    var congestion: Int = 0             // 0...100, higher = busier channel
    var overlapping: Int = 0            // other APs sharing this spectrum

    // Non-optional keys so the table can sort on them.
    var ssidDisplay: String { (ssid?.isEmpty == false) ? ssid! : "(hidden)" }
    var bssidDisplay: String { bssid ?? "—" }
    var noiseSortKey: Int { noise ?? Int.min }
    var snrSortKey: Int { snr ?? Int.min }
    var noiseDisplay: String { noise.map { "\($0) dBm" } ?? "—" }
    var snrDisplay: String { snr.map { "\($0) dB" } ?? "—" }
    var widthDisplay: String { channelWidthMHz > 0 ? "\(channelWidthMHz) MHz" : "—" }
    var congestionLabel: String { Congestion.label(congestion) }
    var utilizationDisplay: String {
        guard let u = channelUtilization else { return "not reported" }
        return "\(u)%" + (stationCount.map { " · \($0) clients" } ?? "")
    }

    /// Rough human rating of the signal.
    var signalRating: String {
        switch rssi {
        case (-50)...: return "Excellent"
        case (-60)...: return "Good"
        case (-70)...: return "Fair"
        case (-80)...: return "Weak"
        default: return "Very weak"
        }
    }
}

/// Details of the network this Mac is currently joined to.
struct ConnectionInfo: Hashable {
    let interfaceName: String
    let hardwareAddress: String?
    let ssid: String?
    let bssid: String?
    let rssi: Int
    let noise: Int
    let transmitRateMbps: Double
    let channel: Int
    let band: String
    let channelWidthMHz: Int
    let phyMode: String
    let countryCode: String?
}

enum ScanError: LocalizedError {
    case noInterface
    case poweredOff

    var errorDescription: String? {
        switch self {
        case .noInterface: return "No Wi-Fi interface found on this Mac."
        case .poweredOff: return "Wi-Fi is turned off. Turn it on to scan."
        }
    }
}

enum WiFiScanner {
    static func interface() -> CWInterface? {
        CWWiFiClient.shared().interface()
    }

    /// Runs an active scan. Blocks for a second or two, so call it off the main thread.
    static func scan() throws -> [WiFiNetwork] {
        guard let iface = interface() else { throw ScanError.noInterface }
        guard iface.powerOn() else { throw ScanError.poweredOff }

        let found = try iface.scanForNetworks(withName: nil, includeHidden: true)

        let currentBSSID = iface.bssid()
        let currentSSID = iface.ssid()
        let currentChannel = iface.wlanChannel()?.channelNumber

        let list: [WiFiNetwork] = found.enumerated().map { index, net in
            let channel = net.wlanChannel?.channelNumber ?? 0
            let isCurrent: Bool
            if let a = net.bssid, let b = currentBSSID {
                isCurrent = a.lowercased() == b.lowercased()
            } else if let a = net.ssid, let b = currentSSID {
                isCurrent = a == b && channel == currentChannel
            } else {
                isCurrent = false
            }

            let rawNoise = net.noiseMeasurement
            let noise: Int? = rawNoise == 0 ? nil : rawNoise
            let band = bandName(net.wlanChannel)

            // Without Location permission macOS hides both SSID and BSSID,
            // so fall back to a per-scan id that is still unique.
            let id = net.bssid?.lowercased()
                ?? "\(net.ssid ?? "hidden")|\(channel)|\(band)|\(index)"

            // Raw beacon data (CWNetwork.informationElementData), read by key
            // so the build works whatever name the SDK exposes it under.
            let ieData = net.responds(to: NSSelectorFromString("informationElementData"))
                ? net.value(forKey: "informationElementData") as? Data
                : nil
            let bssLoad = Congestion.bssLoad(from: ieData)

            return WiFiNetwork(
                id: id,
                ssid: net.ssid,
                bssid: net.bssid,
                rssi: net.rssiValue,
                noise: noise,
                snr: noise.map { net.rssiValue - $0 },
                quality: quality(fromRSSI: net.rssiValue),
                channel: channel,
                band: band,
                channelWidthMHz: widthMHz(net.wlanChannel),
                security: securityName(net),
                countryCode: net.countryCode,
                beaconIntervalTU: net.beaconInterval,
                isCurrent: isCurrent,
                stationCount: bssLoad?.stations,
                channelUtilization: bssLoad?.utilization
            )
        }
        // A scan can report the same access point more than once (common for
        // hidden networks). Keep one entry per BSSID, the strongest.
        var unique: [String: WiFiNetwork] = [:]
        for n in list where n.rssi > (unique[n.id]?.rssi ?? Int.min) {
            unique[n.id] = n
        }
        return Congestion.annotate(Array(unique.values)).sorted { $0.rssi > $1.rssi }
    }

    static func currentConnection() -> ConnectionInfo? {
        guard let iface = interface(), iface.powerOn() else { return nil }
        let channel = iface.wlanChannel()
        return ConnectionInfo(
            interfaceName: iface.interfaceName ?? "en0",
            hardwareAddress: iface.hardwareAddress(),
            ssid: iface.ssid(),
            bssid: iface.bssid(),
            rssi: iface.rssiValue(),
            noise: iface.noiseMeasurement(),
            transmitRateMbps: iface.transmitRate(),
            channel: channel?.channelNumber ?? 0,
            band: bandName(channel),
            channelWidthMHz: widthMHz(channel),
            phyMode: phyModeName(iface.activePHYMode().rawValue),
            countryCode: iface.countryCode()
        )
    }

    // MARK: - Helpers

    /// Common approximation: -100 dBm = 0 %, -50 dBm or better = 100 %.
    static func quality(fromRSSI rssi: Int) -> Int {
        min(100, max(0, 2 * (rssi + 100)))
    }

    // Raw values are used so this compiles against any macOS 13+ SDK.
    static func bandName(_ channel: CWChannel?) -> String {
        switch channel?.channelBand.rawValue ?? 0 {
        case 1: return "2.4 GHz"
        case 2: return "5 GHz"
        case 3: return "6 GHz"
        default: return "?"
        }
    }

    static func widthMHz(_ channel: CWChannel?) -> Int {
        switch channel?.channelWidth.rawValue ?? 0 {
        case 1: return 20
        case 2: return 40
        case 3: return 80
        case 4: return 160
        default: return 0
        }
    }

    static func phyModeName(_ raw: Int) -> String {
        switch raw {
        case 1: return "802.11a"
        case 2: return "802.11b"
        case 3: return "802.11g"
        case 4: return "802.11n (Wi-Fi 4)"
        case 5: return "802.11ac (Wi-Fi 5)"
        case 6: return "802.11ax (Wi-Fi 6)"
        case 7: return "802.11be (Wi-Fi 7)"
        default: return "—"
        }
    }

    /// Most specific security mode the network advertises.
    static func securityName(_ net: CWNetwork) -> String {
        let checks: [(CWSecurity, String)] = [
            (.wpa3Transition, "WPA2/WPA3 Personal"),
            (.wpa3Enterprise, "WPA3 Enterprise"),
            (.wpa3Personal, "WPA3 Personal"),
            (.wpaEnterpriseMixed, "WPA/WPA2 Enterprise"),
            (.wpa2Enterprise, "WPA2 Enterprise"),
            (.wpaEnterprise, "WPA Enterprise"),
            (.wpaPersonalMixed, "WPA/WPA2 Personal"),
            (.wpa2Personal, "WPA2 Personal"),
            (.wpaPersonal, "WPA Personal"),
            (.dynamicWEP, "Dynamic WEP"),
            (.WEP, "WEP"),
            (.none, "Open"),
        ]
        for (mode, label) in checks where net.supportsSecurity(mode) {
            return label
        }
        return "Unknown"
    }
}
