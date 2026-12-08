import Foundation

/// The slice of spectrum a network occupies, in MHz.
struct Span: Hashable {
    let low: Double
    let high: Double

    var width: Double { high - low }

    func overlap(_ other: Span) -> Double {
        max(0, min(high, other.high) - max(low, other.low))
    }
}

/// How busy one channel is, for the channel chart and recommendations.
struct ChannelLoad: Identifiable, Hashable {
    var id: String { "\(band)-\(channel)" }
    let band: String
    let channel: Int
    let score: Int          // 0...100, higher = busier
    let networkCount: Int   // access points that overlap this channel
    let recommended: Bool   // a good channel to move a router to
}

/// Scores how congested each network's channel is.
///
/// macOS does not expose real airtime measurements, so the score is built from
/// what a scan can see: every other access point whose channel overlaps this
/// one, weighted by how strongly it is heard and by how much of the spectrum
/// overlaps. A strong neighbour on the same channel counts fully; a faint one,
/// or one that only clips the edge of the channel, counts for less. Where an
/// access point broadcasts its own measured channel utilisation (the 802.11
/// "BSS Load" element, common on mesh, ISP and office gear), that is blended in.
enum Congestion {

    // MARK: - Labels

    static func label(_ score: Int) -> String {
        switch score {
        case ..<20: return "Clear"
        case ..<40: return "Light"
        case ..<60: return "Moderate"
        case ..<80: return "Busy"
        default: return "Crowded"
        }
    }

    // MARK: - Spectrum geometry

    static func centerMHz(channel: Int, band: String) -> Double? {
        guard channel > 0 else { return nil }
        switch band {
        case "2.4 GHz": return channel == 14 ? 2484 : 2407 + 5 * Double(channel)
        case "5 GHz": return 5000 + 5 * Double(channel)
        case "6 GHz": return 5950 + 5 * Double(channel)
        default: return nil
        }
    }

    /// Spectrum used by a network whose primary channel is `channel`.
    static func span(channel: Int, band: String, widthMHz: Int) -> Span? {
        guard let c = centerMHz(channel: channel, band: band) else { return nil }
        let w = Double(widthMHz > 0 ? widthMHz : 20)

        if band == "2.4 GHz" {
            // 2.4 GHz signals spill about 1 MHz past the nominal 20 MHz, which
            // is why only channels 1, 6 and 11 avoid each other.
            // macOS does not say which side a 40 MHz channel extends to, so
            // treat it as centred on the primary channel.
            let half = w / 2 + 1
            return Span(low: c - half, high: c + half)
        }
        if w <= 20 {
            return Span(low: c - 10, high: c + 10)
        }
        // 5 and 6 GHz bonded channels sit in fixed, aligned blocks.
        let base: Double
        if band == "6 GHz" {
            base = 5945            // lower edge of channel 1
        } else {
            base = c >= 5735 ? 5735 : 5170   // UNII-3 (149+) vs. channels 36–144
        }
        let lowEdge = c - 10
        let start = base + (((lowEdge - base) / w).rounded(.down) * w)
        return Span(low: start, high: start + w)
    }

    // MARK: - Scoring

    /// How much an access point heard at `rssi` contributes: 1 at -50 dBm or
    /// stronger, fading to 0 at -95 dBm.
    static func weight(rssi: Int) -> Double {
        min(1, max(0, Double(rssi + 95) / 45))
    }

    /// Turns summed interference into 0...100 that rises quickly at first and
    /// then levels off: one strong neighbour ≈ 33, two ≈ 55, four ≈ 80.
    static func score(load: Double) -> Int {
        Int((100 * (1 - exp(-load / 2.5))).rounded())
    }

    /// Same router: BSSIDs that share their first five bytes (one box often
    /// broadcasts several networks, which share airtime rather than fight for it).
    static func sameRouter(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        let pa = a.lowercased().split(separator: ":").prefix(5)
        let pb = b.lowercased().split(separator: ":").prefix(5)
        return pa.count == 5 && pa == pb
    }

    /// Interference that a network on `span` would get from `others`.
    static func load(on span: Span, band: String, from others: [WiFiNetwork]) -> (load: Double, count: Int) {
        var total = 0.0
        var count = 0
        for o in others where o.band == band {
            guard let os = Congestion.span(channel: o.channel, band: o.band, widthMHz: o.channelWidthMHz) else { continue }
            let overlap = span.overlap(os)
            guard overlap > 0 else { continue }
            let fraction = min(1, overlap / min(span.width, os.width))
            total += weight(rssi: o.rssi) * fraction
            count += 1
        }
        return (total, count)
    }

    /// Fills in `congestion` and `overlapping` on every network.
    static func annotate(_ nets: [WiFiNetwork]) -> [WiFiNetwork] {
        nets.map { n in
            var n = n
            guard let s = span(channel: n.channel, band: n.band, widthMHz: n.channelWidthMHz) else { return n }
            let others = nets.filter { $0.id != n.id && !sameRouter($0.bssid, n.bssid) }
            let (l, count) = load(on: s, band: n.band, from: others)
            var value = score(load: l)
            if let util = n.channelUtilization {
                // The access point's own measurement is the best evidence there is.
                value = Int((0.5 * Double(value) + 0.5 * Double(util)).rounded())
            }
            n.congestion = value
            n.overlapping = count
            return n
        }
    }

    // MARK: - Channel survey

    /// Channels worth charting for each band. 6 GHz lists only the
    /// "preferred scanning channels" most routers pick from.
    static func candidateChannels(_ band: String) -> [Int] {
        switch band {
        case "2.4 GHz": return Array(1...13)
        case "5 GHz": return Array(stride(from: 36, through: 64, by: 4))
            + Array(stride(from: 100, through: 144, by: 4))
            + Array(stride(from: 149, through: 165, by: 4))
        case "6 GHz": return Array(stride(from: 5, through: 229, by: 16))
        default: return []
        }
    }

    /// How busy each channel in `band` is, as if a 20 MHz network sat on it.
    /// The lowest-scoring channels are marked as recommended (on 2.4 GHz only
    /// 1, 6 and 11 are considered, since the others overlap them).
    static func survey(_ nets: [WiFiNetwork], band: String) -> [ChannelLoad] {
        let channels = candidateChannels(band)
        let scored: [(Int, Int, Int)] = channels.compactMap { ch in
            guard let s = span(channel: ch, band: band, widthMHz: 20) else { return nil }
            let (l, count) = load(on: s, band: band, from: nets)
            return (ch, score(load: l), count)
        }
        let eligible = band == "2.4 GHz" ? scored.filter { [1, 6, 11].contains($0.0) } : scored
        let best = eligible.map { $0.1 }.min() ?? 0
        return scored.map { ch, sc, count in
            ChannelLoad(
                band: band,
                channel: ch,
                score: sc,
                networkCount: count,
                recommended: sc <= best + 3 && eligible.contains { $0.0 == ch }
            )
        }
    }

    /// The single quietest channel in `band`.
    static func bestChannel(_ nets: [WiFiNetwork], band: String) -> ChannelLoad? {
        survey(nets, band: band).filter(\.recommended).min { $0.score < $1.score }
    }

    // MARK: - BSS Load element

    /// Reads the 802.11 BSS Load element (ID 11) from an access point's raw
    /// beacon data: connected-client count and channel utilisation (%).
    static func bssLoad(from ieData: Data?) -> (stations: Int, utilization: Int)? {
        guard let ie = ieData else { return nil }
        let bytes = [UInt8](ie)
        // Normally the data starts at the first element (SSID, ID 0). If it
        // starts with the 12-byte beacon header instead, skip that.
        var i = bytes.first == 0 ? 0 : 12
        while i + 2 <= bytes.count {
            let id = bytes[i]
            let len = Int(bytes[i + 1])
            let start = i + 2
            guard start + len <= bytes.count else { break }
            if id == 11 && len >= 3 {
                let stations = Int(bytes[start]) | (Int(bytes[start + 1]) << 8)
                let util = Int((Double(bytes[start + 2]) / 255 * 100).rounded())
                return (stations, util)
            }
            i = start + len
        }
        return nil
    }
}
