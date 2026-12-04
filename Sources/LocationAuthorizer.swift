import Foundation
import CoreLocation

/// Since macOS 14 (Sonoma), CoreWLAN returns nil for SSID and BSSID unless the
/// app has Location Services permission. This asks for it and tracks the answer.
final class LocationAuthorizer: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var status: CLAuthorizationStatus

    private let manager: CLLocationManager

    override init() {
        let m = CLLocationManager()
        manager = m
        status = m.authorizationStatus
        super.init()
        m.delegate = self
    }

    var isAuthorized: Bool {
        status != .notDetermined && status != .denied && status != .restricted
    }

    var isUndetermined: Bool { status == .notDetermined }

    var statusText: String {
        switch status {
        case .notDetermined: return "not yet requested"
        case .denied: return "denied"
        case .restricted: return "restricted"
        default: return "allowed"
        }
    }

    /// Shows the system prompt the first time. Afterwards the user has to
    /// change it in System Settings.
    func requestIfNeeded() {
        guard status == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
        // On some macOS versions the prompt only appears once location is used.
        manager.startUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        status = manager.authorizationStatus
        if status != .notDetermined {
            manager.stopUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        manager.stopUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Nothing to do: we only need the permission, not an actual location.
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!
}
