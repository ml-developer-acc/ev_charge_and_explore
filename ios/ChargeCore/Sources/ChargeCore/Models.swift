import Foundation

// Data published by scripts/build_data.py on the website (data/index.json, data/tiles/<i>_<j>.json)
// and categories.json. Tiles use compact arrays, so several types decode by hand.

public struct Coordinate: Hashable, Sendable {
    public var lat: Double
    public var lon: Double
    public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }
}

public struct ActivityCategory: Decodable, Hashable, Sendable, Identifiable {
    public let key: String
    public let label: String
    public let emoji: String
    public let minDwell: Int?
    public let facility: Bool?
    public var id: String { key }
    public var isFacility: Bool { facility == true }
}

struct CategoriesFile: Decodable { let categories: [ActivityCategory] }

public struct DataIndex: Decodable, Sendable {
    public let built: String
    public let tileDeg: Double
    public let maxWalkM: Int
    public let perCatCap: Int
    public let chargers: Int
    public let tiles: [String: Int]
    public let attribution: [Attribution]?

    public struct Attribution: Decodable, Sendable { public let name: String; public let licence: String }
}

/// A place near a charger (café, park, …), already resolved to its category.
public struct NearbyPlace: Hashable, Sendable {
    public let coordinate: Coordinate
    public let category: ActivityCategory
    public let name: String?
    /// Walking-distance proxy: metres from the charger (to the nearest edge for parks).
    public let distance: Double
    /// Weekly opening hours, when OpenStreetMap has them.
    public let hours: WeeklyHours?
    /// Set by the ranking: can it be used during this stop, and a label like "open till 18:00".
    public var atStop: HoursAtStop? = nil
}

/// A connector type at a site with its own power, e.g. ("CCS", 150).
public struct Connector: Hashable, Sendable {
    public let name: String
    public let kw: Double?
}

public struct Charger: Sendable, Identifiable {
    public let id: String
    public let coordinate: Coordinate
    public let source: String?          // "ocm" or "osm"
    public let name: String?
    public let operatorName: String?
    public let kw: Double?              // fastest connector at the site
    public let connectors: [Connector]
    public let points: Int?
    public let cost: String?
    public let fee: String?
    public let access: String?
    public let membership: Bool
    public let toilets: Bool
    public let nearby: [NearbyPlace]

    public var title: String { name ?? "EV charger" }

    /// Link to the charger's page on its source (Open Charge Map or OpenStreetMap).
    public var sourceURL: URL? {
        if source == "ocm" { return URL(string: "https://openchargemap.org/site/poi/details/\(id.dropFirst(3))") }
        let kinds: [Character: String] = ["n": "node", "w": "way", "r": "relation"]
        guard let first = id.first, let kind = kinds[first] else { return nil }
        return URL(string: "https://www.openstreetmap.org/\(kind)/\(id.dropFirst())")
    }
}

// MARK: - Tile decoding

/// Raw tile JSON: { places: [[lat, lon, catIndex, name|null]], chargers: [...] }
struct RawTile: Decodable {
    let places: [RawPlace]
    let chargers: [RawCharger]
}

struct RawPlace: Decodable {
    let lat: Double, lon: Double, cat: Int, name: String?, hours: String?
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        lat = try c.decode(Double.self)
        lon = try c.decode(Double.self)
        cat = try c.decode(Int.self)
        name = c.isAtEnd ? nil : try c.decodeIfPresent(String.self)
        hours = c.isAtEnd ? nil : try c.decodeIfPresent(String.self) // newer builds: weekly hours
    }
}

struct RawConnector: Decodable {
    let name: String, kw: Double?
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        name = try c.decode(String.self)
        kw = c.isAtEnd ? nil : try c.decodeIfPresent(Double.self)
    }
}

struct RawCharger: Decodable {
    let id: String
    let lat: Double
    let lon: Double
    let near: [[Double]]
    let src: String?
    let name: String?
    let op: String?
    let kw: Double?
    let cx: [RawConnector]?
    let sk: [String]?           // older builds: connector names only
    let pts: Int?
    let cost: String?
    let fee: String?
    let acc: String?
    let mem: Bool?
    let wc: Bool?
}

extension Charger {
    init(raw r: RawCharger, places: [RawPlace], categories: [ActivityCategory]) {
        id = r.id
        coordinate = Coordinate(lat: r.lat, lon: r.lon)
        source = r.src
        name = r.name
        operatorName = r.op
        kw = r.kw
        connectors = r.cx.map { $0.map { Connector(name: $0.name, kw: $0.kw) } }
            ?? (r.sk ?? []).map { Connector(name: $0, kw: nil) }
        points = r.pts
        cost = r.cost
        fee = r.fee
        access = r.acc
        membership = r.mem ?? false
        toilets = r.wc ?? false
        nearby = r.near.compactMap { pair in
            guard pair.count == 2, let i = Int(exactly: pair[0]), places.indices.contains(i) else { return nil }
            let p = places[i]
            guard categories.indices.contains(p.cat) else { return nil }
            return NearbyPlace(coordinate: Coordinate(lat: p.lat, lon: p.lon), category: categories[p.cat], name: p.name,
                               distance: pair[1], hours: WeeklyHours(p.hours))
        }
    }
}

// MARK: - Testing hook

/// Decode a tile from JSON text (used by CoreCheck to build test chargers through the real decoding path).
public func testDecodeTile(_ json: String) throws -> [Charger] {
    let raw = try JSONDecoder().decode(RawTile.self, from: Data(json.utf8))
    return raw.chargers.map { Charger(raw: $0, places: raw.places, categories: []) }
}
