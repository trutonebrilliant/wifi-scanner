import Foundation
import SwiftUI

@MainActor
final class ScannerModel: ObservableObject {
    @Published private(set) var networks: [WiFiNetwork] = []
    @Published private(set) var connection: ConnectionInfo?
    @Published private(set) var history: [String: [Int]] = [:]   // id -> recent RSSI samples
    @Published private(set) var lastScan: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var isScanning = false

    @Published var autoRefresh = true { didSet { reschedule() } }
    @Published var interval: Double = 5 { didSet { reschedule() } }

    static let historyLength = 120

    private var timer: Timer?

    func start() {
        scan()
        reschedule()
    }

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        Task {
            let (result, conn) = await Task.detached(priority: .userInitiated) {
                (Result(catching: { try WiFiScanner.scan() }), WiFiScanner.currentConnection())
            }.value
            self.apply(result, conn)
        }
    }

    private func apply(_ result: Result<[WiFiNetwork], Error>, _ conn: ConnectionInfo?) {
        isScanning = false
        connection = conn
        switch result {
        case .success(let nets):
            networks = nets
            lastError = nil
            lastScan = Date()
            var h = history
            for n in nets {
                var samples = h[n.id] ?? []
                samples.append(n.rssi)
                if samples.count > Self.historyLength {
                    samples.removeFirst(samples.count - Self.historyLength)
                }
                h[n.id] = samples
            }
            // Forget networks that have not been seen for a while.
            let seen = Set(nets.map(\.id))
            if h.count > 500 { h = h.filter { seen.contains($0.key) } }
            history = h
        case .failure(let error):
            lastError = error.localizedDescription
        }
    }

    private func reschedule() {
        timer?.invalidate()
        timer = nil
        guard autoRefresh else { return }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scan() }
        }
    }
}
