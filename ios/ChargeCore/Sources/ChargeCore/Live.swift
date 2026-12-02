import Foundation

/// Live availability at a site, from an operator's open data via the Cloudflare Worker (worker/).
public struct LiveStatus: Sendable, Hashable {
    public let coordinate: Coordinate
    public let free: Int, inUse: Int, down: Int, unknown: Int
    public let updated: Date?
    public let operatorName: String

    public var total: Int { free + inUse + down + unknown }
    public var isStale: Bool { updated.map { Date().timeIntervalSince($0) > 3 * 3600 } ?? true }

    public enum State: Sendable { case free, busy, down }
    public var state: State { free > 0 ? .free : inUse > 0 ? .busy : .down }

    public var headline: String {
        free > 0 ? "\(free) of \(total) free" : inUse > 0 ? "All \(total) in use" : "Out of order"
    }
}

struct LiveFeedResponse: Decodable {
    let feed: String
    let `operator`: String
    let locations: [Row]

    struct Row: Decodable {
        let lat: Double, lon: Double, free: Int, inUse: Int, down: Int, unknown: Int, updatedMs: Double?
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            lat = try c.decode(Double.self); lon = try c.decode(Double.self)
            free = try c.decode(Int.self); inUse = try c.decode(Int.self)
            down = try c.decode(Int.self); unknown = try c.decode(Int.self)
            updatedMs = try c.decodeIfPresent(Double.self)
        }
    }
}

public enum LiveMatcher {
    /// Networks with a live feed, and how their chargers are named in the charger data.
    public static let feeds: [(feed: String, pattern: NSRegularExpression)] = [
        ("mfg", regex(#"\bmfg\b|motor fuel|ev ?power"#)),
        ("clenergy", regex("clenergy")),
    ]

    /// Chargers clearly labelled as another network never borrow a feed's status, even at the same site
    /// (e.g. GeniePoint in a Morrisons car park next to MFG's chargers on the forecourt).
    static let otherNetworks = regex(#"geniepoint|equans|tesla|instavolt|gridserve|ionity|osprey|bp ?pulse|shell|ubitricity|pod ?point|char\.?gy|source london|connected kerb|be\.?ev|believ|fastned|evyve|zapgo|blink|chargepoint|swarco|chargeplace|allego|evolt|raw charging|sainsbury|tesco|esb|mer\b|wattif|vend ?electric|liberty charge|first bus|roam"#)

    static func regex(_ p: String) -> NSRegularExpression {
        // Patterns are fixed above, so this cannot fail at runtime.
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Nearest feed site within 150 m when the charger names that network, within 60 m when it names no
    /// network; nothing when it names a different one.
    public static func status(for ch: Charger, feeds: [String: [LiveStatus]]) -> LiveStatus? {
        let label = "\(ch.operatorName ?? "") \(ch.name ?? "")"
        var best: LiveStatus?, bestD = Double.infinity
        for (feed, pattern) in Self.feeds {
            let named = matches(pattern, label)
            if !named && matches(otherNetworks, label) { continue }
            let limit = named ? 150.0 : 60.0
            for s in feeds[feed] ?? [] {
                if abs(s.coordinate.lat - ch.coordinate.lat) > 0.002 || abs(s.coordinate.lon - ch.coordinate.lon) > 0.003 { continue }
                let d = Geo.distance(ch.coordinate, s.coordinate)
                if d <= limit && d < bestD { best = s; bestD = d }
            }
        }
        return best
    }
}
