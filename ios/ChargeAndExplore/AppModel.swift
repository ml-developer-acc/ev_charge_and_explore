import MapKit
import Observation
import SwiftUI
import ChargeCore

enum SearchMode: String, CaseIterable, Identifiable {
    case near, journey
    var id: String { rawValue }
    var label: String { self == .near ? "Near a place" : "On a journey" }
}

/// Which part of a journey to stop in, as fractions of the route's length.
enum StopWindow: String, CaseIterable, Identifiable {
    case halfway, early, later, anywhere
    var id: String { rawValue }
    var label: String {
        switch self {
        case .halfway: "Around halfway"
        case .early: "Early in the journey"
        case .later: "Later in the journey"
        case .anywhere: "Anywhere along the way"
        }
    }
    var range: ClosedRange<Double> {
        switch self {
        case .halfway: 0.3...0.7
        case .early: 0.1...0.45
        case .later: 0.55...0.9
        case .anywhere: 0...1
        }
    }
}

enum Dwell {
    static let options = [20, 45, 90, 180]
    static func label(_ m: Int) -> String {
        switch m {
        case 20: "20 min · quick top-up"
        case 45: "45 min"
        case 90: "1½ hours"
        default: "3 hours or more"
        }
    }
    static func short(_ m: Int) -> String {
        switch m {
        case 20: "20 min stop"
        case 45: "45 min stop"
        case 90: "1½ hour stop"
        default: "3+ hour stop"
        }
    }
}

enum MapLook: String, CaseIterable, Identifiable {
    case standard, satellite
    var id: String { rawValue }
}

struct Journey {
    let route: MKRoute
    let from: CLLocationCoordinate2D
    let to: CLLocationCoordinate2D
    let sampled: SampledRoute
}

@Observable
@MainActor
final class AppModel {
    // MARK: What you're looking for
    var mode: SearchMode = .near { didSet { if oldValue != mode { modeChanged() } } }
    var placeText = ""
    var placeIsMyLocation = false
    var placePicked: PickedPlace?
    var fromText = ""
    var fromIsMyLocation = false
    var fromPicked: PickedPlace?
    var toText = ""
    var toPicked: PickedPlace?
    var stopWindow: StopWindow = .halfway
    var dwell = 45
    var activities: Set<String> = ["coffee", "food"]
    var speeds: Set<SpeedBand> = SpeedBand.all
    var connectors: Set<ConnectorGroup> = []
    var needToilets = false
    var radiusKm = 10
    var corridorKm = 3
    var journeyOrder = false { didSet { if oldValue != journeyOrder { sortResults() } } }

    // MARK: Data
    private(set) var categories: [ActivityCategory] = []
    private(set) var dataInfo: DataIndex?
    var activityCategories: [ActivityCategory] { categories.filter { !$0.isFacility } }

    // MARK: Results and map
    enum Phase { case editing, results }
    var phase: Phase = .editing
    private(set) var results: [RankedCharger] = []
    var shownCount = 25
    var selectedID: String?
    var mapSelection: String? { didSet { if let id = mapSelection, id != selectedID { openCharger(id) } } }
    var path: [String] = []
    private(set) var origin: CLLocationCoordinate2D?
    private(set) var journey: Journey?
    private(set) var walkRadius: Double = 720
    var summaryTitle = ""
    var summaryDetail = ""
    var note: String?
    var errorMessage: String?
    var isLoading = false
    var loadingText = ""
    var camera: MapCameraPosition = AppModel.homeCamera
    var detent: PresentationDetent = .medium
    var mapLook: MapLook = .standard

    private let client = DataClient()
    let location = LocationManager()
    private var speedsBeforeJourney: Set<SpeedBand>?

    var listed: ArraySlice<RankedCharger> { results.prefix(shownCount) }
    /// Unlisted matches drawn as small dots (capped: thousands of map markers would be slow).
    var mapDots: ArraySlice<RankedCharger> { results.dropFirst(shownCount).prefix(400) }
    var selected: RankedCharger? { selectedID.flatMap { id in results.first { $0.id == id } } }
    func charger(_ id: String) -> RankedCharger? { results.first { $0.id == id } }
    func rank(of id: String) -> Int? { results.firstIndex { $0.id == id }.map { $0 + 1 } }

    var activityLabels: String {
        activityCategories.filter { activities.contains($0.key) }.map { $0.label.lowercased() }.joined(separator: ", ")
    }

    /// Filters that differ from the defaults for this mode.
    var activeFilters: [String] {
        let defaults = mode == .journey ? SpeedBand.journeyDefault : SpeedBand.all
        var out: [String] = []
        if speeds != defaults {
            out.append(SpeedBand.allCases.filter { speeds.contains($0) }.map(\.label).joined(separator: ", "))
        }
        if !connectors.isEmpty { out.append(ConnectorGroup.allCases.filter { connectors.contains($0) }.map(\.label).joined(separator: ", ")) }
        if needToilets { out.append("Toilets") }
        if mode == .near && radiusKm != 10 { out.append("Within \(radiusKm) km") }
        if mode == .journey && corridorKm != 3 { out.append("\(corridorKm) km detour") }
        return out
    }

    // MARK: Loading

    func loadMeta() async {
        do {
            let (cats, idx) = try await client.loadMeta()
            categories = cats
            dataInfo = idx
        } catch {
            errorMessage = "Couldn't load charger data. Check your connection and try again."
        }
    }

    private func modeChanged() {
        // On a journey you need range: rapid and ultra-rapid by default; restore the old choice on the way back.
        if mode == .journey {
            speedsBeforeJourney = speeds
            speeds = SpeedBand.journeyDefault
        } else if let saved = speedsBeforeJourney {
            speeds = saved
        }
        clearResults()
    }

    func clearResults() {
        results = []
        journey = nil
        origin = nil
        selectedID = nil
        mapSelection = nil
        path = []
        note = nil
        phase = .editing
    }

    func editSearch() {
        phase = .editing
        path = []
        selectedID = nil
        mapSelection = nil
        detent = .medium
    }

    // MARK: Search

    func search() async {
        guard !activities.isEmpty else { errorMessage = "Pick at least one thing to do while you charge."; return }
        guard !speeds.isEmpty else { errorMessage = "Pick at least one charger speed in Filters."; return }
        errorMessage = nil
        note = nil
        isLoading = true
        defer { isLoading = false }
        do {
            if categories.isEmpty { await loadMeta() }
            let options = SearchOptions(dwellMinutes: dwell, activities: activities, speeds: speeds,
                                        connectors: connectors, needToilets: needToilets)
            walkRadius = options.walkRadius
            switch mode {
            case .near: try await searchNear(options)
            case .journey: try await searchJourney(options)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func point(for text: String, myLocation: Bool, picked: PickedPlace?, emptyMessage: String) async throws -> CLLocationCoordinate2D {
        if myLocation { loadingText = "Getting your location…"; return try await location.current() }
        // A suggestion the person tapped: use its exact spot, as long as the text still matches it.
        if let picked, picked.title == text { return picked.coordinate }
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw AppError.missingPlace(emptyMessage) }
        loadingText = "Finding \(q)…"
        return try await Places.find(q)
    }

    private func searchNear(_ o: SearchOptions) async throws {
        let p = try await point(for: placeText, myLocation: placeIsMyLocation, picked: placePicked, emptyMessage: "Enter a place, or use your current location.")
        loadingText = "Loading chargers…"
        let near = try await client.chargers(near: Coordinate(p), radius: Double(radiusKm) * 1000)
        let ranked = Ranker.rank(near.map { ($0.charger, $0.distance, nil, 0) }, options: o, detourScale: 20_000)
        origin = p
        journey = nil
        let walk = Geo.walkMinutes(o.walkRadius)
        guard !ranked.isEmpty else {
            results = []
            errorMessage = near.isEmpty
                ? "No chargers found within \(radiusKm) km. Try a bigger area in Filters."
                : "\(near.count) chargers nearby, but none with \(activityLabels) within a \(walk)-minute walk. Try a longer stop, more activities or fewer filters."
            return
        }
        showResults(ranked,
                    title: placeIsMyLocation ? "Your location" : placeText.trimmingCharacters(in: .whitespaces),
                    detail: "\(Dwell.short(dwell)) · \(activityLabels)",
                    note: "With \(activityLabels) within a \(walk)-minute walk.")
        fit(points: ranked.prefix(10).map(\.charger.coordinate.cl) + [p])
    }

    private func searchJourney(_ o: SearchOptions) async throws {
        let a = try await point(for: fromText, myLocation: fromIsMyLocation, picked: fromPicked, emptyMessage: "Enter where you're starting from.")
        let b = try await point(for: toText, myLocation: false, picked: toPicked, emptyMessage: "Enter where you're going.")
        loadingText = "Planning the route…"
        let route = try await Places.drive(from: a, to: b)
        let sampled = SampledRoute(coordinates: route.polyline.coordinates.map(Coordinate.init), distance: route.distance,
                                   duration: route.expectedTravelTime)
        loadingText = "Finding chargers along the way…"
        let corridor = Double(corridorKm) * 1000
        let window = stopWindow.range
        let along = try await client.chargers(along: sampled, corridor: corridor)
            .filter { window.contains($0.along / route.distance) }
        let ranked = Ranker.rank(along.map { ($0.charger, 2 * $0.offRoute, $0.along,
                                              route.expectedTravelTime * $0.along / route.distance / 60) }, // arrival, minutes from now
                                 options: o, detourScale: 4_000)
        journey = Journey(route: route, from: a, to: b, sampled: sampled)
        origin = nil
        let trip = "\(Format.km(route.distance)), \(Format.duration(route.expectedTravelTime))"
        guard !ranked.isEmpty else {
            results = []
            errorMessage = along.isEmpty
                ? "Your route is \(trip). No chargers within \(corridorKm) km of it \(stopWindow.label.lowercased()). Try a wider detour or another stopping point."
                : "Your route is \(trip). \(along.count) chargers \(stopWindow.label.lowercased()), but none match. Try a longer stop, more activities or fewer filters."
            fit(route: route)
            return
        }
        let fromName = fromIsMyLocation ? "My location" : fromText.trimmingCharacters(in: .whitespaces)
        showResults(ranked,
                    title: "\(fromName) → \(toText.trimmingCharacters(in: .whitespaces))",
                    detail: "\(trip) · stopping \(stopWindow.label.lowercased())",
                    note: "Within \(corridorKm) km of the route, with \(activityLabels) nearby.")
        fit(route: route)
    }

    private func showResults(_ ranked: [RankedCharger], title: String, detail: String, note: String) {
        results = ranked
        sortResults()
        shownCount = 25
        selectedID = nil
        mapSelection = nil
        path = []
        summaryTitle = title
        summaryDetail = detail
        self.note = note
        phase = .results
        detent = .medium
        refreshLive()
    }

    private func sortResults() {
        guard !results.isEmpty else { return }
        if journeyOrder && journey != nil {
            results.sort { ($0.along ?? 0) < ($1.along ?? 0) }
        } else {
            results.sort { $0.score > $1.score }
        }
    }

    func showMore() {
        shownCount += 25
        refreshLive()
    }

    /// Live availability for the listed chargers (MFG EV Power and Clenergy for now).
    func refreshLive() {
        Task {
            let feeds = await client.liveFeeds()
            for i in results.indices.prefix(shownCount) {
                results[i].live = LiveMatcher.status(for: results[i].charger, feeds: feeds)
            }
        }
    }

    // MARK: Selection and camera

    func openCharger(_ id: String) {
        guard let r = charger(id) else { return }
        if let i = results.firstIndex(where: { $0.id == id }), i >= shownCount {
            shownCount = (i / 25 + 1) * 25 // a small dot: list down to it
            refreshLive()
        }
        selectedID = id
        mapSelection = id
        path = [id]
        if detent == .height(SheetDetents.peek) { detent = .medium }
        let span = 0.012
        // Shift the centre down so the charger sits in the part of the map the sheet doesn't cover.
        camera = .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: r.charger.coordinate.lat - span * 0.3, longitude: r.charger.coordinate.lon),
            span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)))
    }

    func closeCharger() {
        selectedID = nil
        mapSelection = nil
    }

    /// Frame points in the part of the map above the half-height sheet.
    private func fit(points: [CLLocationCoordinate2D]) {
        guard !points.isEmpty else { return }
        let lats = points.map(\.latitude), lons = points.map(\.longitude)
        let minLat = lats.min()!, maxLat = lats.max()!, minLon = lons.min()!, maxLon = lons.max()!
        camera = Self.framing(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
    }

    /// A camera showing a box of coordinates in the part of the screen above the half-height sheet.
    /// The screen is ~2.15x taller than wide; the visible map is roughly its top 45%.
    static func framing(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) -> MapCameraPosition {
        let aspect = 2.15
        let midLat = (minLat + maxLat) / 2
        let cosLat = cos(midLat * .pi / 180)
        let latSpan = max(maxLat - minLat, 0.015)            // at least ~1.5 km tall
        let widthAsLat = (maxLon - minLon) * cosLat           // east-west extent in "latitude degrees"
        // Tall enough that the points fill the top ~42% of the screen, and wide enough for their east-west extent.
        let viewSpan = max(latSpan / 0.42, widthAsLat * aspect) * 1.12
        // Put the points' middle about a quarter of the way down the screen.
        let centreLat = midLat - viewSpan * 0.27
        return .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centreLat, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: viewSpan, longitudeDelta: viewSpan / cosLat / aspect)))
    }

    /// Great Britain above the sheet, for the start screen.
    static let homeCamera = framing(minLat: 50.0, maxLat: 58.7, minLon: -6.2, maxLon: 1.8)

    private func fit(route: MKRoute) {
        fit(points: route.polyline.coordinates)
    }

    // MARK: Screenshot/demo hooks (debug builds only)

    #if DEBUG
    /// Launch arguments for automated screenshots, e.g. `-demoNear "St Albans"`, `-demoJourney "Bath|London"`,
    /// `-demoSelect 1`, `-demoDetent large`.
    func runDemoIfRequested() async {
        let d = UserDefaults.standard
        if let place = d.string(forKey: "demoNear") {
            placeText = place
            await search()
        } else if let trip = d.string(forKey: "demoJourney") {
            let parts = trip.split(separator: "|").map(String.init)
            guard parts.count == 2 else { return }
            mode = .journey
            fromText = parts[0]
            toText = parts[1]
            await search()
        }
        if let n = d.string(forKey: "demoSelect").flatMap(Int.init), results.indices.contains(n - 1) {
            try? await Task.sleep(for: .seconds(1.5))
            openCharger(results[n - 1].id)
        }
        switch d.string(forKey: "demoDetent") {
        case "large": detent = .large
        case "peek": detent = .height(SheetDetents.peek)
        default: break
        }
    }
    #endif
}

enum SheetDetents {
    static let peek: CGFloat = 96
}
