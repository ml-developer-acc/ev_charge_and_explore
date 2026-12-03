// Checks ChargeCore's logic, then runs a real search against the published data.
//   swift run CoreCheck [lat lon]
import ChargeCore
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "  ok   \(what)" : "  FAIL \(what)")
    if !ok { failures += 1 }
}

print("Logic checks")
check(Geo.walkRadius(dwellMinutes: 20) == 320 && Geo.walkRadius(dwellMinutes: 45) == 720 && Geo.walkRadius(dwellMinutes: 180) == 1200,
      "walk radius 20/45/180 min -> 320/720/1200 m")
check([3.7, 7, 22, 24.9, 25, 50, 99, 100, 350].map { SpeedBand(kw: $0) } == [.slow, .fast, .fast, .fast, .rapid, .rapid, .rapid, .ultra, .ultra]
      && SpeedBand(kw: nil) == .unknown, "speed bands match the website")

func charger(kw: Double?, _ cx: [(String, Double?)]) -> Charger {
    // Build through the same decoding path the app uses.
    let cxJSON = cx.map { "[\"\($0.0)\", \($0.1.map { String($0) } ?? "null")]" }.joined(separator: ",")
    let json = #"{"places":[],"chargers":[{"id":"t1","lat":51.5,"lon":-0.1,"near":[],"#
        + (kw.map { #""kw":\#($0),"# } ?? "") + #""cx":[\#(cxJSON)]}]}"#
    return try! ChargeCore.testDecodeTile(json).first!
}
let mixed = charger(kw: 50, [("CCS", 50), ("Type 2", 7)])
let all = SpeedBand.all
check(ChargerFilter.match(mixed, speeds: all, connectors: [])?.band == .rapid, "mixed site, no filters -> rapid 50 kW")
check(ChargerFilter.match(mixed, speeds: all, connectors: [.type2])?.kw == 7, "mixed site, Type 2 only -> fast 7 kW")
check(ChargerFilter.match(mixed, speeds: [.rapid, .ultra], connectors: [.type2]) == nil, "Type 2 + rapid speeds -> excluded")
check(ChargerFilter.match(charger(kw: 22, []), speeds: all, connectors: [.ccs]) == nil, "no connector info + CCS filter -> excluded")
check(ChargerFilter.match(charger(kw: 150, [("CCS", nil)]), speeds: all, connectors: [.ccs])?.band == .ultra, "connector without power uses site kW")
check(ChargerFilter.match(charger(kw: nil, []), speeds: [.fast], connectors: []) == nil, "unknown speed excluded when Unknown unticked")

// Opening hours: the same cases as the website's checks.
let wk = WeeklyHours("420-1080|420-1080|420-1080|420-1080|420-1080|480-1020|")!   // Mo-Fr 7-18, Sa 8-17, Su closed
func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Int { d * 1440 + h * 60 + m }
func stop(_ w: WeeklyHours?, _ t: Int) -> String { let s = HoursAtStop(w, arrival: t, dwell: 45); return "\(s.usable)|\(s.label)" }
check(stop(wk, at(1, 12)) == "true|open till 18:00", "hours: Tue 12:00 -> open till 18:00")
check(stop(wk, at(1, 17, 30)) == "true|closes 18:00", "hours: Tue 17:30 -> closes during stop")
check(stop(wk, at(1, 17, 50)) == "false|closes 18:00", "hours: only 10 min left -> left out")
check(stop(wk, at(1, 6, 45)) == "true|opens 07:00", "hours: opens just after arrival -> counts")
check(stop(wk, at(6, 12)) == "false|closed", "hours: Sunday closed -> left out")
check(stop(wk, at(6, 23, 50)) == "false|closed", "hours: Sunday night wraps into Monday")
check(stop(nil, at(1, 12)) == "true|", "hours: unknown -> counts")
check(stop(WeeklyHours("||||1020-1440|0-120,1020-1440|0-120"), at(5, 23, 30)) == "true|open till 02:00", "hours: bar past midnight")
check(stop(WeeklyHours(Array(repeating: "0-1440", count: 7).joined(separator: "|")), at(2, 3)) == "true|open 24 hours", "hours: 24/7")

print("\nReal data")
let args = CommandLine.arguments
let origin = args.count >= 3 ? Coordinate(lat: Double(args[1])!, lon: Double(args[2])!) : Coordinate(lat: 51.7520, lon: -0.3360) // St Albans
// CORE_SITE points at another copy of the data (e.g. a local test build) instead of the live site.
let client = ProcessInfo.processInfo.environment["CORE_SITE"].map { DataClient(site: URL(fileURLWithPath: $0, isDirectory: true)) } ?? DataClient()
do {
    let started = Date()
    let (cats, idx) = try await client.loadMeta()
    print("  data built \(idx.built), \(idx.chargers) sites, \(cats.count) categories")
    let near = try await client.chargers(near: origin, radius: 10_000)
    // CORE_NOW (minutes since Monday, UK) fixes the time so results can be compared with the website's.
    let now = ProcessInfo.processInfo.environment["CORE_NOW"].flatMap(Int.init) ?? UKTime.minutesSinceMonday()
    let ranked = Ranker.rank(near.map { ($0.charger, $0.distance, nil, 0) }, options: SearchOptions(), detourScale: 20_000, now: now)
    print(String(format: "  %d chargers within 10 km -> %d matches (%.2fs)", near.count, ranked.count, Date().timeIntervalSince(started)))
    for (i, r) in ranked.prefix(10).enumerated() {
        print(String(format: "  %2d. %@ | %@ %@ | %.0f m | score %.3f", i + 1, r.charger.title, r.match.band.label,
                     r.match.kw.map { String(format: "%.0f kW", $0) } ?? "", r.detour, r.score))
    }
    print("  TOP10_IDS " + ranked.prefix(10).map(\.charger.id).joined(separator: ","))
    print("  places left out as closed (all matches): \(ranked.reduce(0) { $0 + $1.closedLeftOut })")

    let feeds = await client.liveFeeds()
    print("  live feeds: " + feeds.map { "\($0.key) \($0.value.count) sites" }.sorted().joined(separator: ", "))
    let withLive = ranked.compactMap { r in LiveMatcher.status(for: r.charger, feeds: feeds).map { (r, $0) } }
    print("  matches with live status: \(withLive.count)")
    for (r, l) in withLive.prefix(3) { print("    \(r.charger.title): \(l.headline) (\(l.operatorName))") }
} catch {
    print("  FAIL loading real data: \(error.localizedDescription)")
    failures += 1
}

print(failures == 0 ? "\nAll checks passed" : "\n\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
