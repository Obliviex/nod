import CoreLocation
import CoreWLAN

struct Spot: Codable, Identifiable, Equatable { var id = UUID(); var name: String; var latitude: Double; var longitude: Double }

/// Trusted Wi-Fi networks and spots. macOS only tells an app the Wi-Fi's name once it may know the location.
@MainActor
final class Places: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var on: Bool { didSet { UserDefaults.standard.set(on, forKey: "placesOn"); if on { ask() } } }
    @Published var networks: [String] { didSet { UserDefaults.standard.set(networks, forKey: "networks") } }
    @Published var spots: [Spot] { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(spots), forKey: "spots") } }
    @Published private(set) var here: CLLocation?
    @Published private(set) var status: CLAuthorizationStatus = .notDetermined
    nonisolated static let reach = 100.0
    private let manager = CLLocationManager()

    override init() {
        on = UserDefaults.standard.bool(forKey: "placesOn")
        networks = UserDefaults.standard.stringArray(forKey: "networks") ?? []
        spots = UserDefaults.standard.data(forKey: "spots").flatMap { try? JSONDecoder().decode([Spot].self, from: $0) } ?? []
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 20
        status = manager.authorizationStatus
        if on { ask() }
    }
    func ask() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
    }
    var network: String? { CWWiFiClient.shared().interface()?.ssid() }

    nonisolated static func trusted(on: Bool, network: String?, here: CLLocation?, networks: [String], spots: [Spot], now: Date = Date()) -> Bool {
        if !on { return true }
        if let network, networks.contains(network) { return true }
        // an old or vague position says nothing about where the Mac is now
        guard let here, now.timeIntervalSince(here.timestamp) < 900, here.horizontalAccuracy >= 0, here.horizontalAccuracy <= reach else { return false }
        return spots.contains { here.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) <= reach }
    }
    var trustedNow: Bool { Places.trusted(on: on, network: network, here: here, networks: networks, spots: spots) }
    func refresh() { if on { manager.requestLocation() } }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) { let last = l.last; Task { @MainActor in self.here = last } }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError e: Error) {}
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let s = m.authorizationStatus
        Task { @MainActor in self.status = s; if self.on, s == .authorizedAlways { self.manager.startUpdatingLocation() } }
    }
}
