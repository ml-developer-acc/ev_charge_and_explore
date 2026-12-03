import Foundation

/// What the person wants: stop length, activities and filters.
public struct SearchOptions: Sendable {
    public var dwellMinutes: Int
    public var activities: Set<String>          // category keys
    public var speeds: Set<SpeedBand>
    public var connectors: Set<ConnectorGroup>
    public var needToilets: Bool

    public init(dwellMinutes: Int = 45, activities: Set<String> = ["coffee", "food"],
                speeds: Set<SpeedBand> = SpeedBand.all, connectors: Set<ConnectorGroup> = [], needToilets: Bool = false) {
        self.dwellMinutes = dwellMinutes
        self.activities = activities
        self.speeds = speeds
        self.connectors = connectors
        self.needToilets = needToilets
    }

    public var walkRadius: Double { Geo.walkRadius(dwellMinutes: dwellMinutes) }
}

/// A charger that matched, with what's nearby and its score.
public struct RankedCharger: Sendable, Identifiable {
    public let charger: Charger
    public let match: ChargerMatch
    public let activities: [NearbyPlace]          // selected activities within the walk, nearest first
    public let perCategory: [String: Int]         // category key -> count (capped per the data build)
    public let hasToilets: Bool
    public let score: Double
    /// Places of the chosen kinds left out because they're closed during the stop.
    public let closedLeftOut: Int
    /// Near a place: metres from you. On a journey: metres off the route.
    public let detour: Double
    /// Journey only: metres into the journey.
    public let along: Double?
    public var live: LiveStatus?

    public var id: String { charger.id }

    /// Rough energy added in the stop (the car's own limit may be lower).
    public func kwhAdded(dwellMinutes: Int) -> Int? {
        guard let kw = match.kw else { return nil }
        return Int((kw * Double(dwellMinutes) / 60).rounded())
    }

    public func isSlow(dwellMinutes: Int) -> Bool { (match.kw ?? 99) < 22 && dwellMinutes <= 60 }
}

public enum Ranker {
    /// Score and sort chargers. `detour` gives each charger's out-of-your-way distance; `detourScale` sets how
    /// hard detours count (20 km near a place, 4 km on a journey, where detours are there-and-back).
    /// `now` is minutes since Monday 00:00 UK time; each candidate's `arrivalOffset` (minutes) is added to it, so on a
    /// journey opening hours are checked for when you'd reach that charger.
    public static func rank(_ candidates: [(charger: Charger, detour: Double, along: Double?, arrivalOffset: Double)],
                            options o: SearchOptions, detourScale: Double,
                            now: Int = UKTime.minutesSinceMonday()) -> [RankedCharger] {
        let walk = o.walkRadius
        var out: [RankedCharger] = []
        for (ch, detour, along, arrivalOffset) in candidates {
            guard let m = ChargerFilter.match(ch, speeds: o.speeds, connectors: o.connectors) else { continue }
            let nearby = ch.nearby.filter { $0.distance <= walk }.sorted { $0.distance < $1.distance }
            let hasToilets = ch.toilets || nearby.contains { $0.category.key == "toilets" }
            if o.needToilets && !hasToilets { continue }
            let arrival = now + Int(arrivalOffset.rounded())
            var closedLeftOut = 0
            let acts: [NearbyPlace] = nearby.compactMap { p in
                guard o.activities.contains(p.category.key) else { return nil }
                var q = p
                q.atStop = HoursAtStop(p.hours, arrival: arrival, dwell: o.dwellMinutes)
                if q.atStop?.usable == false { closedLeftOut += 1; return nil }
                return q
            }
            if acts.isEmpty { continue }

            // Closer and named places count more, a mix of categories counts more, activities that don't
            // suit the stop length count less, with diminishing returns per category.
            var perCat: [String: Int] = [:]
            var score = 0.0
            for p in acts {
                let n = (perCat[p.category.key] ?? 0) + 1
                perCat[p.category.key] = n
                let closeness = 1 - p.distance / walk
                let fit = o.dwellMinutes >= (p.category.minDwell ?? 0) ? 1.0 : 0.35
                let known = p.atStop?.known == true ? 1.0 : 0.9 // a place known to be open beats unknown hours
                score += (0.4 + closeness) * (p.name != nil ? 1 : 0.5) * fit * known / sqrt(Double(n))
            }
            score *= 1 + 0.25 * Double(perCat.count - 1)
            score /= 1 + detour / detourScale
            // How much charge you'd get in the stop: full credit at 20 kWh (~70 miles).
            if let kw = m.kw {
                score *= 0.55 + 0.45 * min(1, kw * Double(o.dwellMinutes) / 60 / 20)
            } else {
                score *= 0.8
            }
            out.append(RankedCharger(charger: ch, match: m, activities: acts, perCategory: perCat,
                                     hasToilets: hasToilets, score: score, closedLeftOut: closedLeftOut,
                                     detour: detour, along: along, live: nil))
        }
        return out.sorted { $0.score > $1.score }
    }
}
