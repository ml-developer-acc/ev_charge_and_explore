import Foundation

/// Loads the published charger data and live status, caching tiles in memory.
public actor DataClient {
    public static let siteURL = URL(string: "https://ml-developer-acc.github.io/ev_charge_and_explore/")!
    public static let liveURL = URL(string: "https://charge-and-explore-status.charge-and-explore.workers.dev/")!

    private let session: URLSession
    private let site: URL
    private let live: URL
    private var categories: [ActivityCategory] = []
    private var index: DataIndex?
    private var tiles: [String: Task<[Charger], Error>] = [:]
    private var liveFeeds: (at: Date, value: [String: [LiveStatus]])?

    public init(session: URLSession = .shared, site: URL = DataClient.siteURL, live: URL = DataClient.liveURL) {
        self.session = session
        self.site = site
        self.live = live
    }

    public enum LoadError: LocalizedError {
        case http(Int, String)
        public var errorDescription: String? {
            switch self { case let .http(code, what): "Couldn't load \(what) (HTTP \(code))." }
        }
    }

    private func get<T: Decodable>(_ url: URL, as: T.Type, fresh: Bool = false) async throws -> T {
        var req = URLRequest(url: url)
        if fresh { req.cachePolicy = .reloadRevalidatingCacheData }
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LoadError.http(http.statusCode, url.lastPathComponent)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Categories and the data index (small; always checked for a newer copy).
    @discardableResult
    public func loadMeta() async throws -> (categories: [ActivityCategory], index: DataIndex) {
        if let index, !categories.isEmpty { return (categories, index) }
        async let cats = get(site.appendingPathComponent("categories.json"), as: CategoriesFile.self, fresh: true)
        async let idx = get(site.appendingPathComponent("data/index.json"), as: DataIndex.self, fresh: true)
        let (c, i) = try await (cats, idx)
        categories = c.categories
        index = i
        return (categories, i)
    }

    private func tile(_ key: String) async throws -> [Charger] {
        if let t = tiles[key] { return try await t.value }
        let (cats, idx) = try await loadMeta()
        var comps = URLComponents(url: site.appendingPathComponent("data/tiles/\(key).json"), resolvingAgainstBaseURL: false)!
        if !site.isFileURL { // a new weekly build never mixes with cached tiles (not needed for local test copies)
            comps.queryItems = [URLQueryItem(name: "v", value: idx.built)]
        }
        let url = comps.url!
        let task = Task { () throws -> [Charger] in
            let raw = try await get(url, as: RawTile.self)
            return raw.chargers.map { Charger(raw: $0, places: raw.places, categories: cats) }
        }
        tiles[key] = task
        do { return try await task.value } catch { tiles[key] = nil; throw error }
    }

    private func load(tiles keys: some Sequence<String>) async throws -> [Charger] {
        try await withThrowingTaskGroup(of: [Charger].self) { group in
            for k in keys { group.addTask { try await self.tile(k) } }
            return try await group.reduce(into: []) { $0 += $1 }
        }
    }

    /// Chargers within `radius` metres of a point, with their distance from it.
    public func chargers(near c: Coordinate, radius: Double) async throws -> [(charger: Charger, distance: Double)] {
        let (_, idx) = try await loadMeta()
        let keys = Geo.tileKeys(around: c, radius: radius, tileDeg: idx.tileDeg, existing: Set(idx.tiles.keys))
        return try await load(tiles: keys)
            .map { ($0, Geo.distance(c, $0.coordinate)) }
            .filter { $0.1 <= radius }
    }

    /// Chargers within `corridor` metres of a route, with metres off the route and into the journey.
    public func chargers(along route: SampledRoute, corridor: Double) async throws -> [(charger: Charger, offRoute: Double, along: Double)] {
        let (_, idx) = try await loadMeta()
        let keys = route.tileKeys(corridor: corridor, tileDeg: idx.tileDeg, existing: Set(idx.tiles.keys))
        let grid = route.grid()
        return try await load(tiles: keys).compactMap { ch in
            route.position(of: ch.coordinate, within: corridor, grid: grid).map { (ch, $0.offRoute, $0.along) }
        }
    }

    /// Live feeds, refreshed at most once a minute. Failures give an empty result: live data is a bonus.
    public func liveFeeds() async -> [String: [LiveStatus]] {
        if let cached = liveFeeds, Date().timeIntervalSince(cached.at) < 60 { return cached.value }
        var out: [String: [LiveStatus]] = [:]
        await withTaskGroup(of: (String, [LiveStatus]).self) { group in
            for (feed, _) in LiveMatcher.feeds {
                let url = live.appendingPathComponent("status/\(feed)")
                group.addTask {
                    guard let r = try? await self.get(url, as: LiveFeedResponse.self, fresh: true) else { return (feed, []) }
                    return (feed, r.locations.map {
                        LiveStatus(coordinate: Coordinate(lat: $0.lat, lon: $0.lon), free: $0.free, inUse: $0.inUse,
                                   down: $0.down, unknown: $0.unknown,
                                   updated: $0.updatedMs.map { Date(timeIntervalSince1970: $0 / 1000) }, operatorName: r.operator)
                    })
                }
            }
            for await (feed, rows) in group { out[feed] = rows }
        }
        liveFeeds = (Date(), out)
        return out
    }
}
