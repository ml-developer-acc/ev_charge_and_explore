import MapKit
import SwiftUI
import ChargeCore

struct ChargerDetailView: View {
    let id: String
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL
    /// Apple Maps place card being shown, and which place is being looked up.
    @State private var placeCard: MKMapItem?
    @State private var lookingUp: String?

    var body: some View {
        if let item = model.charger(id) {
            content(item)
        } else {
            ContentUnavailableView("Charger not found", systemImage: "bolt.slash")
        }
    }

    private func content(_ item: RankedCharger) -> some View {
        let ch = item.charger
        let dark = scheme == .dark
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    if let rank = model.rank(of: id) {
                        Text("#\(rank) for your stop").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Text(ch.title).font(.title2.weight(.bold))
                    if let op = ch.operatorName { Text(op).foregroundStyle(.secondary) }
                }

                if let live = item.live {
                    HStack(spacing: 12) {
                        Image(systemName: live.state == .free ? "bolt.circle.fill" : live.state == .busy ? "hourglass.circle.fill" : "exclamationmark.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(live.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(live.headline).font(.headline)
                            Text([live.inUse > 0 ? "\(live.inUse) in use" : nil, live.down > 0 ? "\(live.down) out of order" : nil,
                                  live.updatedAgo.map { "updated \($0)" }].compactMap { $0 }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                            Text("Live from \(live.operatorName)\(live.isStale ? " · may be out of date" : "")")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(live.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                }

                HStack(spacing: 10) {
                    Button {
                        let c = ch.coordinate
                        if let url = URL(string: "https://maps.apple.com/?daddr=\(c.lat),\(c.lon)&dirflg=d") { openURL(url) }
                    } label: {
                        Label("Navigate", systemImage: "arrow.triangle.turn.up.right.diamond.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    if let url = ch.sourceURL {
                        Link(destination: url) {
                            Label("Details", systemImage: "info.circle").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .controlSize(.large)

                section("Charging") {
                    row("Speed") {
                        HStack(spacing: 6) {
                            Swatch(band: item.match.band, dark: dark)
                            Text(item.match.band.label + (item.match.kw.map { " · \(Format.kw($0))" } ?? ""))
                        }
                    }
                    if !ch.connectors.isEmpty {
                        row("Connectors") {
                            Text(ch.connectors.map { c in c.kw.map { "\(c.name) \(Format.kw($0))" } ?? c.name }.joined(separator: "\n"))
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    if let kwh = item.kwhAdded(dwellMinutes: model.dwell) {
                        row("In \(model.dwell) min") { Text("up to ~\(kwh) kWh") }
                    }
                    if let pts = ch.points { row("Chargers") { Text("\(pts)") } }
                    if ch.fee == "no" {
                        row("Price") { Text("Free") }
                    } else if let cost = ch.cost {
                        row("Price") { Text(cost).multilineTextAlignment(.trailing) }
                    }
                    if ch.access == "customers" { row("Access") { Text("Customers only") } }
                    if ch.membership { row("Access") { Text("App or membership needed") } }
                    if item.isSlow(dwellMinutes: model.dwell) {
                        Label("Slow charger: you won't add much range in this stop", systemImage: "tortoise.fill")
                            .font(.subheadline).foregroundStyle(.orange)
                    }
                }

                section("Within a \(Geo.walkMinutes(model.walkRadius))-minute walk") {
                    ForEach(Array(item.activities.prefix(20).enumerated()), id: \.offset) { i, p in
                        if i > 0 { Divider() }
                        Button { openPlace(p) } label: { placeRow(p) }
                            .buttonStyle(.plain)
                            .disabled(p.name == nil)
                    }
                    if item.closedLeftOut > 0 {
                        Label("\(item.closedLeftOut) more \(item.closedLeftOut == 1 ? "place is" : "places are") closed during your stop",
                              systemImage: "moon.zzz")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if item.hasToilets {
                        HStack(spacing: 10) {
                            Text("🚻").frame(width: 24)
                            Text("Toilets nearby")
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { if model.path.isEmpty { model.closeCharger() } }
        .mapItemDetailSheet(item: $placeCard)
        #if DEBUG
        // Screenshot hook: `-demoPlace 1` opens the first named place's card.
        .task {
            guard let n = UserDefaults.standard.string(forKey: "demoPlace").flatMap(Int.init),
                  let item = model.charger(id) else { return }
            let named = item.activities.filter { $0.name != nil }
            guard named.indices.contains(n - 1) else { return }
            try? await Task.sleep(for: .seconds(1))
            openPlace(named[n - 1])
        }
        #endif
    }

    private func placeRow(_ p: NearbyPlace) -> some View {
        HStack(spacing: 10) {
            Text(p.category.emoji).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name ?? p.category.label).lineLimit(1)
                HStack(spacing: 4) {
                    Text(p.category.label)
                    if let hrs = p.atStop, hrs.known {
                        Text("·")
                        Text(hrs.label).foregroundStyle(hrs.soon ? Color.orange : Color.green)
                    } else if p.name != nil {
                        Text("· hours not listed")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(Geo.walkMinutes(p.distance)) min").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            if p.name != nil {
                if lookingUp == p.name {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
        }
        .contentShape(Rectangle())
    }

    /// Show Apple's place card (hours, ratings, photos); if Apple Maps doesn't know the place, search for it there.
    private func openPlace(_ p: NearbyPlace) {
        guard let name = p.name, lookingUp == nil else { return }
        lookingUp = name
        Task {
            defer { lookingUp = nil }
            if let item = await Places.appleMapItem(named: name, near: p.coordinate.cl) {
                placeCard = item
            } else if let url = Places.appleMapsSearchURL(name, near: p.coordinate.cl) {
                openURL(url)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            VStack(alignment: .leading, spacing: 10) { content() }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func row<V: View>(_ label: String, @ViewBuilder _ value: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            value()
        }
        .font(.subheadline)
    }
}
