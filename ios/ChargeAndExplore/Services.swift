import CoreLocation
import Foundation
import MapKit
import ChargeCore

enum AppError: LocalizedError {
    case notFound(String)
    case noRoute
    case locationDenied
    case locationUnavailable
    case missingPlace(String)

    var errorDescription: String? {
        switch self {
        case let .notFound(q): "Couldn't find “\(q)”. Try a town, postcode or address."
        case .noRoute: "Couldn't plan a driving route between those places."
        case .locationDenied: "Location access is off. Turn it on in Settings → Charge & Explore, or type a place instead."
        case .locationUnavailable: "Couldn't get your location just now. Try again, or type a place instead."
        case let .missingPlace(what): what
        }
    }
}

extension Coordinate {
    init(_ c: CLLocationCoordinate2D) { self.init(lat: c.latitude, lon: c.longitude) }
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

extension MKMapItem {
    static func at(_ c: CLLocationCoordinate2D) -> MKMapItem {
        if #available(iOS 26.0, *) {
            return MKMapItem(location: CLLocation(latitude: c.latitude, longitude: c.longitude), address: nil)
        }
        return MKMapItem(placemark: MKPlacemark(coordinate: c))
    }

    var coordinate: CLLocationCoordinate2D {
        if #available(iOS 26.0, *) { return location.coordinate }
        return placemark.coordinate
    }
}

/// Apple's place search and driving directions (free in iPhone apps).
enum Places {
    static let ukRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 54.4, longitude: -2.6),
        span: MKCoordinateSpan(latitudeDelta: 11, longitudeDelta: 11))

    static func find(_ query: String) async throws -> CLLocationCoordinate2D {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        req.region = ukRegion
        req.resultTypes = [.address, .pointOfInterest]
        let resp = try await MKLocalSearch(request: req).start()
        guard let item = resp.mapItems.first else { throw AppError.notFound(query) }
        return item.coordinate
    }

    static func drive(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) async throws -> MKRoute {
        let req = MKDirections.Request()
        req.source = .at(a)
        req.destination = .at(b)
        req.transportType = .automobile
        let resp = try await MKDirections(request: req).calculate()
        guard let route = resp.routes.first else { throw AppError.noRoute }
        return route
    }
}

/// Place suggestions as you type (Apple's search completer, as in the Maps app), biased to the UK.
@MainActor
final class PlaceSuggester: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published private(set) var suggestions: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.region = Places.ukRegion
        completer.resultTypes = [.address, .pointOfInterest]
        // UK-only app: keep suggestions inside the region rather than just preferring it (iOS 18+).
        completer.regionPriority = .required
    }

    func update(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespaces)
        if q.count < 2 {
            completer.cancel()
            suggestions = []
        } else {
            completer.queryFragment = q
        }
    }

    func clear() {
        completer.cancel()
        suggestions = []
    }

    nonisolated func completerDidUpdateResults(_ c: MKLocalSearchCompleter) {
        // Drop repeats (Apple sometimes returns the same place twice) and anything clearly outside the UK.
        let abroad = ["United States", "Australia", "Canada", "New Zealand", "Ireland", "France", "Jamaica", "South Africa"]
        var seen = Set<String>()
        let results = c.results.filter { r in
            let key = "\(r.title)|\(r.subtitle)"
            guard seen.insert(key).inserted else { return false }
            let lastPart = r.subtitle.split(separator: ",").last?.trimmingCharacters(in: .whitespaces) ?? ""
            return !abroad.contains(lastPart)
        }
        Task { @MainActor in self.suggestions = Array(results.prefix(5)) }
    }

    nonisolated func completer(_ c: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in self.suggestions = [] }
    }

    /// The exact coordinate of a picked suggestion.
    static func resolve(_ s: MKLocalSearchCompletion) async throws -> CLLocationCoordinate2D {
        let resp = try await MKLocalSearch(request: MKLocalSearch.Request(completion: s)).start()
        guard let item = resp.mapItems.first else { throw AppError.notFound(s.title) }
        return item.coordinate
    }
}

/// A place the person picked from the suggestions, so searching uses it without looking the name up again.
struct PickedPlace: Equatable {
    let title: String
    let coordinate: CLLocationCoordinate2D
    static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
    }
}

extension MKPolyline {
    var coordinates: [CLLocationCoordinate2D] {
        let pts = points()
        return (0..<pointCount).map { pts[$0].coordinate }
    }
}

extension Places {
    /// Find a named place in Apple Maps near a spot, for its place card (hours, ratings, photos).
    /// Returns nil when Apple has nothing by that name within ~250 m.
    static func appleMapItem(named name: String, near c: CLLocationCoordinate2D) async -> MKMapItem? {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = name
        req.region = MKCoordinateRegion(center: c, latitudinalMeters: 800, longitudinalMeters: 800)
        req.resultTypes = .pointOfInterest
        req.regionPriority = .required
        guard let items = try? await MKLocalSearch(request: req).start().mapItems else { return nil }
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        return items
            .map { ($0, CLLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude).distance(from: here)) }
            .filter { $0.1 < 250 }
            .min { $0.1 < $1.1 }?.0
    }

    /// Apple Maps search for a name near a spot (fallback when there's no place card).
    static func appleMapsSearchURL(_ name: String, near c: CLLocationCoordinate2D) -> URL? {
        var comps = URLComponents(string: "https://maps.apple.com/")
        comps?.queryItems = [URLQueryItem(name: "q", value: name), URLQueryItem(name: "sll", value: "\(c.latitude),\(c.longitude)")]
        return comps?.url
    }
}

/// One-shot location requests, asking permission the first time.
@MainActor
final class LocationManager: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var waiting: [CheckedContinuation<CLLocationCoordinate2D, Error>] = []

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    var isAuthorized: Bool {
        [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus)
    }

    func current() async throws -> CLLocationCoordinate2D {
        if [.denied, .restricted].contains(manager.authorizationStatus) { throw AppError.locationDenied }
        return try await withCheckedThrowingContinuation { cont in
            waiting.append(cont)
            if manager.authorizationStatus == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else {
                manager.requestLocation()
            }
        }
    }

    private func finish(_ result: Result<CLLocationCoordinate2D, Error>) {
        let conts = waiting
        waiting.removeAll()
        conts.forEach { $0.resume(with: result) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let status = m.authorizationStatus
        Task { @MainActor in
            guard !self.waiting.isEmpty else { return }
            switch status {
            case .authorizedWhenInUse, .authorizedAlways: self.manager.requestLocation()
            case .denied, .restricted: self.finish(.failure(AppError.locationDenied))
            default: break
            }
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let c = locations.last?.coordinate else { return }
        Task { @MainActor in self.finish(.success(c)) }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(.failure(AppError.locationUnavailable)) }
    }
}
