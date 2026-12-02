import Foundation

public enum Geo {
    /// Great-circle distance in metres.
    public static func distance(_ a: Coordinate, _ b: Coordinate) -> Double {
        let r = 6_371_000.0, rad = Double.pi / 180
        let dLat = (b.lat - a.lat) * rad, dLon = (b.lon - a.lon) * rad
        let s = pow(sin(dLat / 2), 2) + cos(a.lat * rad) * cos(b.lat * rad) * pow(sin(dLon / 2), 2)
        return 2 * r * asin(min(1, sqrt(s)))
    }

    public static let walkMetresPerMinute = 80.0   // ~4.8 km/h

    /// Longest one-way walk that leaves time to do something: 20% of the stop, 4–15 minutes.
    public static func walkRadius(dwellMinutes: Int) -> Double {
        let minutes = min(15, max(4, Double(dwellMinutes) * 0.2))
        return (minutes * walkMetresPerMinute).rounded()
    }

    public static func walkMinutes(_ metres: Double) -> Int { max(1, Int((metres / walkMetresPerMinute).rounded())) }

    /// Data tiles (TILE_DEG squares, keyed "i_j") overlapping a circle.
    public static func tileKeys(around c: Coordinate, radius: Double, tileDeg: Double, existing: Set<String>) -> [String] {
        let dLat = radius / 111_320
        let dLon = radius / (111_320 * cos(c.lat * .pi / 180))
        var keys: [String] = []
        for i in Int(floor((c.lat - dLat) / tileDeg))...Int(floor((c.lat + dLat) / tileDeg)) {
            for j in Int(floor((c.lon - dLon) / tileDeg))...Int(floor((c.lon + dLon) / tileDeg)) where existing.contains("\(i)_\(j)") {
                keys.append("\(i)_\(j)")
            }
        }
        return keys
    }
}

/// A driving route reduced to points every ~400 m, each with its distance from the start.
public struct SampledRoute: Sendable {
    public struct Sample: Sendable { public let coordinate: Coordinate; public let metres: Double }
    public let samples: [Sample]
    public let distance: Double       // metres
    public let duration: TimeInterval // seconds

    public static let spacing = 400.0

    public init(coordinates: [Coordinate], distance: Double, duration: TimeInterval) {
        var out: [Sample] = []
        if let first = coordinates.first { out.append(Sample(coordinate: first, metres: 0)) }
        var total = 0.0, sinceLast = 0.0
        for i in coordinates.indices.dropFirst() {
            let d = Geo.distance(coordinates[i - 1], coordinates[i])
            total += d
            sinceLast += d
            if sinceLast >= Self.spacing || i == coordinates.count - 1 {
                out.append(Sample(coordinate: coordinates[i], metres: total))
                sinceLast = 0
            }
        }
        samples = out
        self.distance = distance
        self.duration = duration
    }

    /// Tiles within `corridor` metres of the route.
    public func tileKeys(corridor: Double, tileDeg: Double, existing: Set<String>) -> Set<String> {
        let pad = corridor / 111_320 * 1.7 // generous in longitude at UK latitudes
        var keys = Set<String>()
        for s in samples {
            let c = s.coordinate
            for i in Int(floor((c.lat - pad) / tileDeg))...Int(floor((c.lat + pad) / tileDeg)) {
                for j in Int(floor((c.lon - pad) / tileDeg))...Int(floor((c.lon + pad) / tileDeg)) where existing.contains("\(i)_\(j)") {
                    keys.insert("\(i)_\(j)")
                }
            }
        }
        return keys
    }

    /// Nearest route sample to a point, if within `corridor` metres: (metres off route, metres into the journey).
    public func position(of point: Coordinate, within corridor: Double, grid: RouteGrid) -> (offRoute: Double, along: Double)? {
        var best: Sample?, bestD = Double.infinity
        for s in grid.samples(near: point, reach: corridor) {
            let d = Geo.distance(point, s.coordinate)
            if d < bestD { bestD = d; best = s }
        }
        guard let b = best, bestD <= corridor else { return nil }
        return (bestD, b.metres)
    }

    public func grid() -> RouteGrid { RouteGrid(samples: samples) }
}

/// Route samples bucketed on a ~5 km grid so each charger only checks the route points near it.
public struct RouteGrid: Sendable {
    static let cell = 0.05
    private var buckets: [Int64: [SampledRoute.Sample]] = [:]

    private static func key(_ i: Int, _ j: Int) -> Int64 { Int64(i) << 32 | Int64(UInt32(bitPattern: Int32(j))) }

    init(samples: [SampledRoute.Sample]) {
        for s in samples {
            let k = Self.key(Int(floor(s.coordinate.lat / Self.cell)), Int(floor(s.coordinate.lon / Self.cell)))
            buckets[k, default: []].append(s)
        }
    }

    func samples(near p: Coordinate, reach: Double) -> [SampledRoute.Sample] {
        let r = Int(ceil(reach / 111_320 / Self.cell * 1.7)) + 1
        let ci = Int(floor(p.lat / Self.cell)), cj = Int(floor(p.lon / Self.cell))
        var out: [SampledRoute.Sample] = []
        for di in -r...r {
            for dj in -r...r { out += buckets[Self.key(ci + di, cj + dj)] ?? [] }
        }
        return out
    }
}
