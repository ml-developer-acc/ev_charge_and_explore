import Foundation

/// Charger speed bands (UK convention), matching the website.
public enum SpeedBand: String, CaseIterable, Sendable, Identifiable {
    case slow, fast, rapid, ultra, unknown
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .slow: "Slow"
        case .fast: "Fast"
        case .rapid: "Rapid"
        case .ultra: "Ultra-rapid"
        case .unknown: "Unknown"
        }
    }

    public var range: String {
        switch self {
        case .slow: "under 7 kW"
        case .fast: "7–22 kW"
        case .rapid: "25–99 kW"
        case .ultra: "100 kW+"
        case .unknown: "speed not recorded"
        }
    }

    public init(kw: Double?) {
        guard let kw, kw > 0 else { self = .unknown; return }
        self = kw < 7 ? .slow : kw < 25 ? .fast : kw < 100 ? .rapid : .ultra
    }

    /// Defaults: every speed near a place; rapid and ultra-rapid on a journey (you need range).
    public static let all: Set<SpeedBand> = Set(allCases)
    public static let journeyDefault: Set<SpeedBand> = [.rapid, .ultra]
}

/// Connector filter groups; names match the data build (scripts/build_data.py, scripts/ocm.py).
public enum ConnectorGroup: String, CaseIterable, Sendable, Identifiable {
    case type2, ccs, chademo, tesla, plug
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .type2: "Type 2"
        case .ccs: "CCS"
        case .chademo: "CHAdeMO"
        case .tesla: "Tesla"
        case .plug: "3-pin plug"
        }
    }

    var names: Set<String> {
        switch self {
        case .type2: ["Type 2", "Type 2 (tethered)"]
        case .ccs: ["CCS", "CCS1"]
        case .chademo: ["CHAdeMO"]
        case .tesla: ["Tesla", "NACS"]
        case .plug: ["3-pin plug"]
        }
    }
}

/// The connectors you could use at a site after filtering, and the fastest of them.
public struct ChargerMatch: Sendable {
    public let usable: [Connector]
    public let kw: Double?
    public let band: SpeedBand
}

public enum ChargerFilter {
    /// Speed and connector filters applied together, per connector: "Type 2 + Rapid" excludes a site whose
    /// Type 2 is only 7 kW even if its CCS is 50 kW. Returns nil if the charger doesn't qualify.
    public static func match(_ ch: Charger, speeds: Set<SpeedBand>, connectors: Set<ConnectorGroup>) -> ChargerMatch? {
        var usable = ch.connectors
        if !connectors.isEmpty {
            let names = connectors.reduce(into: Set<String>()) { $0.formUnion($1.names) }
            usable = usable.filter { names.contains($0.name) }
            if usable.isEmpty { return nil }
        }
        // A connector without its own power figure is assumed to run at the site's top speed.
        let kws = usable.compactMap { $0.kw ?? ch.kw }.filter { $0 > 0 }
        let kw: Double? = kws.max() ?? (connectors.isEmpty ? ch.kw : nil)
        let band = SpeedBand(kw: kw)
        return speeds.contains(band) ? ChargerMatch(usable: usable, kw: kw, band: band) : nil
    }
}
