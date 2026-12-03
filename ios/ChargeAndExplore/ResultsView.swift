import SwiftUI
import ChargeCore

struct ResultsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        @Bindable var model = model
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                // What you searched for, with a way back to change it.
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.summaryTitle).font(.headline).lineLimit(1)
                        Text(model.summaryDetail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Button("Edit") { model.editSearch() }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
                .padding(.top, 10)

                HStack {
                    Text("\(model.results.count) chargers").font(.title3.weight(.bold))
                    if model.journey != nil {
                        Spacer()
                        Picker("Sort", selection: $model.journeyOrder) {
                            Text("Best match").tag(false)
                            Text("Journey order").tag(true)
                        }
                        .pickerStyle(.menu)
                    }
                }
                if let note = model.note {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }

                ForEach(Array(model.listed.enumerated()), id: \.element.id) { i, r in
                    Button { model.openCharger(r.id) } label: {
                        ChargerRow(rank: i + 1, item: r, dwell: model.dwell, dark: scheme == .dark, inJourney: model.journey != nil,
                                   journeyDuration: model.journey.map { $0.route.expectedTravelTime / $0.route.distance })
                    }
                    .buttonStyle(.plain)
                }

                if model.results.count > model.shownCount {
                    let left = model.results.count - model.shownCount
                    Button("Show \(min(25, left)) more (\(left) left)") { model.showMore() }
                        .frame(maxWidth: .infinity)
                        .buttonStyle(.bordered)
                }
                Credits()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct ChargerRow: View {
    let rank: Int
    let item: RankedCharger
    let dwell: Int
    let dark: Bool
    let inJourney: Bool
    /// Seconds of driving per metre of route, for "about 1 h 30 min in".
    let journeyDuration: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                Text("\(rank)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(SpeedPalette.ink(item.match.band, dark: dark))
                    .frame(width: 26, height: 26)
                    .background(SpeedPalette.fill(item.match.band, dark: dark), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.charger.title).font(.body.weight(.semibold)).lineLimit(2)
                    if let sub = subtitle { Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(distanceText).font(.subheadline.weight(.semibold)).monospacedDigit()
                    if let extra = distanceExtra { Text(extra).font(.caption2).foregroundStyle(.secondary) }
                }
            }

            FlowLayout(spacing: 6) {
                Tag {
                    Swatch(band: item.match.band, dark: dark, size: 8)
                    Text(item.match.band.label).fontWeight(.semibold)
                    if let kw = item.match.kw { Text(Format.kw(kw)) }
                }
                if let live = item.live {
                    Tag(tint: live.tint) {
                        Circle().fill(live.tint).frame(width: 6, height: 6)
                        Text(live.headline).fontWeight(.semibold)
                        if let ago = live.updatedAgo { Text("· \(ago)") }
                    }
                }
                if item.charger.fee == "no" {
                    Tag { Text("Free") }
                } else if let cost = item.charger.cost {
                    Tag { Text(Format.shortCost(cost)) }
                }
                if item.charger.access == "customers" { Tag { Text("Customers only") } }
                if item.charger.membership { Tag { Text("App or membership") } }
            }

            // Nearest few named places, then counts by type.
            FlowLayout(spacing: 6) {
                ForEach(Array(item.activities.filter { $0.name != nil }.prefix(3).enumerated()), id: \.offset) { _, p in
                    HStack(spacing: 4) {
                        Text(p.category.emoji)
                        Text(p.name ?? "").lineLimit(1)
                        Text("\(Geo.walkMinutes(p.distance)) min").foregroundStyle(.secondary)
                        if let hrs = p.atStop, hrs.known {
                            Text("· \(hrs.label)").foregroundStyle(hrs.soon ? Color.orange : Color.green)
                        }
                    }
                    .font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.25)))
                }
                Text(counts)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 4)
            }

            if item.isSlow(dwellMinutes: dwell) {
                Label("Slow charger: you won't add much range in this stop", systemImage: "tortoise.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }

    private var subtitle: String? {
        let parts = [item.charger.operatorName, item.charger.points.map { "\($0) \($0 == 1 ? "charger" : "chargers")" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var distanceText: String {
        if inJourney, let along = item.along { return "\(Int((along / 1000).rounded())) km in" }
        return Format.km(item.detour)
    }

    private var distanceExtra: String? {
        guard inJourney, let along = item.along, let perMetre = journeyDuration else { return nil }
        return "\(Format.duration(along * perMetre)) · \(String(format: "%.1f", item.detour / 2000)) km off"
    }

    private var counts: String {
        var s = item.perCategory.sorted { $0.key < $1.key }.compactMap { key, n -> String? in
            guard let c = item.activities.first(where: { $0.category.key == key })?.category else { return nil }
            return "\(c.emoji) \(n >= 10 ? "10+" : "\(n)")"
        }.joined(separator: "  ")
        if item.hasToilets { s += "  🚻" }
        return s
    }
}
