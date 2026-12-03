import Foundation

/// A place's weekly opening hours, from OpenStreetMap via scripts/opening_hours.py (mirrors app.js).
/// Times are minutes since Monday 00:00, UK time.
public struct WeeklyHours: Hashable, Sendable {
    public struct Span: Hashable, Sendable { public let start: Int, end: Int }
    public static let dayMinutes = 1440

    /// Monday first; an empty day means closed.
    public let days: [[Span]]

    /// "420-1080|…" (7 days); nil when the hours aren't known.
    public init?(_ text: String?) {
        guard let text, !text.isEmpty else { return nil }
        let parts = text.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 7 else { return nil }
        var days: [[Span]] = []
        for d in parts {
            var spans: [Span] = []
            for r in d.split(separator: ",") {
                let ab = r.split(separator: "-").compactMap { Int($0) }
                guard ab.count == 2 else { return nil }
                spans.append(Span(start: ab[0], end: ab[1]))
            }
            days.append(spans)
        }
        self.days = days
    }

    private func day(_ d: Int) -> [Span] { days[((d % 7) + 7) % 7] }

    /// Minutes open between `from` and `from + length` (may run past midnight or Sunday).
    public func openMinutes(from: Int, length: Int) -> Int {
        let dm = Self.dayMinutes
        var total = 0
        for d in Int(floor(Double(from) / Double(dm)))...Int(floor(Double(from + length) / Double(dm))) {
            for s in day(d) {
                let lo = max(from, d * dm + s.start), hi = min(from + length, d * dm + s.end)
                if hi > lo { total += hi - lo }
            }
        }
        return total
    }

    /// If open at `at`, when it next closes (following opening past midnight); Int.max if it never does.
    public func closingTime(at: Int) -> Int? {
        let dm = Self.dayMinutes
        var t = at
        for _ in 0..<8 {
            let d = Int(floor(Double(t) / Double(dm))), m = t - d * dm
            guard let span = day(d).first(where: { $0.start <= m && m < $0.end }) else { return t == at ? nil : t }
            t = d * dm + span.end
            if span.end < dm { return t }
        }
        return Int.max
    }

    /// Next opening time at or after `at`, within a week.
    public func openingTime(at: Int) -> Int? {
        let dm = Self.dayMinutes
        let first = Int(floor(Double(at) / Double(dm)))
        for d in first...(first + 7) {
            for s in day(d) where d * dm + s.start >= at { return d * dm + s.start }
        }
        return nil
    }
}

/// Whether a place can be used during a stop, and a short label for it.
public struct HoursAtStop: Hashable, Sendable {
    public let known: Bool
    public let usable: Bool
    /// Closes during the stop.
    public let soon: Bool
    /// "open till 18:00", "closes 17:30", "opens 10:00", "open 24 hours", "closed", or "" when unknown.
    public let label: String

    /// A place counts if it's open for at least the first half-hour's worth of the stop (or the whole stop, if
    /// shorter). Unknown hours count.
    public init(_ hours: WeeklyHours?, arrival: Int, dwell: Int) {
        guard let h = hours else { known = false; usable = true; soon = false; label = ""; return }
        known = true
        let need = min(dwell, 30)
        usable = h.openMinutes(from: arrival, length: dwell) >= need
        if let closes = h.closingTime(at: arrival) {
            if closes == Int.max {
                soon = false; label = "open 24 hours"
            } else {
                soon = closes < arrival + dwell
                label = soon ? "closes \(Self.clock(closes))" : "open till \(Self.clock(closes))"
            }
        } else {
            soon = false
            let opens = h.openingTime(at: arrival)
            label = usable && opens != nil ? "opens \(Self.clock(opens!))" : "closed"
        }
    }

    static func clock(_ t: Int) -> String {
        let m = ((t % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", m / 60, m % 60)
    }
}

public enum UKTime {
    /// Minutes since Monday 00:00 in UK time (the hours are UK local time, whatever the device's time zone).
    public static func minutesSinceMonday(_ date: Date = Date()) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/London")!
        let c = cal.dateComponents([.weekday, .hour, .minute], from: date)
        let mondayFirst = ((c.weekday ?? 2) + 5) % 7 // Calendar: 1 = Sunday
        return mondayFirst * 1440 + (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
}
