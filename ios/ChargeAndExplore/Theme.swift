import SwiftUI
import ChargeCore

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Speed colours: one hue, stronger = faster. The same scales as the website, checked with a colour-blind-safety
/// validator against light and dark map backgrounds.
enum SpeedPalette {
    private static let light: [SpeedBand: UInt32] = [.slow: 0x519CED, .fast: 0x2370CD, .rapid: 0x1757AC, .ultra: 0x0E3D7E, .unknown: 0x8A8F96]
    private static let dark: [SpeedBand: UInt32] = [.slow: 0x338CED, .fast: 0x6AABF1, .rapid: 0x9DC8F7, .ultra: 0xCCE3FD, .unknown: 0xA3A8AE]
    // Text that reads on each fill (worked out from each colour's brightness).
    private static let lightInk: Set<SpeedBand> = [.slow]
    private static let darkInk: Set<SpeedBand> = [.fast, .rapid, .ultra, .unknown]

    static func fill(_ b: SpeedBand, dark isDark: Bool) -> Color { Color(hex: (isDark ? dark : light)[b] ?? 0x8A8F96) }
    static func ink(_ b: SpeedBand, dark isDark: Bool) -> Color {
        (isDark ? darkInk : lightInk).contains(b) ? Color(hex: 0x0B1A33) : .white
    }
}

/// Wraps children onto new rows, like text.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxWidth { y += rowHeight + spacing; x = 0; rowHeight = 0 }
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { y += rowHeight + spacing; x = bounds.minX; rowHeight = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
    }
}

/// A rounded toggle chip.
struct Chip: View {
    let title: String
    var leading: AnyView? = nil
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isOn { Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(.tint) }
                if let leading { leading }
                Text(title).font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(isOn ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.background), in: Capsule())
            .overlay(Capsule().strokeBorder(isOn ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: 1))
            .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Small coloured circle used in the speed key, chips and tags.
struct Swatch: View {
    let band: SpeedBand
    let dark: Bool
    var size: CGFloat = 10
    var body: some View {
        Circle()
            .fill(SpeedPalette.fill(band, dark: dark))
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
            .shadow(color: .black.opacity(0.2), radius: 0.5)
    }
}

/// A small rounded label: speed, live status, price, …
struct Tag<Content: View>: View {
    var tint: Color? = nil
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: 5) { content }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background((tint ?? Color.secondary).opacity(tint == nil ? 0.12 : 0.16), in: Capsule())
            .foregroundStyle(tint ?? .primary)
    }
}

extension LiveStatus {
    var tint: Color {
        if isStale { return .secondary }
        switch state {
        case .free: return .green
        case .busy: return .orange
        case .down: return .red
        }
    }

    var updatedAgo: String? {
        guard let updated else { return nil }
        let mins = Int(Date().timeIntervalSince(updated) / 60)
        if mins < 1 { return "just now" }
        if mins < 60 { return "\(mins) min ago" }
        let h = mins / 60
        return h < 48 ? "\(h) h ago" : "\(h / 24) days ago"
    }
}

enum Format {
    static func duration(_ seconds: TimeInterval) -> String {
        let mins = Int((seconds / 60).rounded())
        if mins < 60 { return "\(mins) min" }
        let h = mins / 60, m = mins % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    static func km(_ metres: Double) -> String {
        metres < 10_000 ? String(format: "%.1f km", metres / 1000) : "\(Int((metres / 1000).rounded())) km"
    }

    static func kw(_ kw: Double) -> String {
        kw == kw.rounded() ? "\(Int(kw)) kW" : String(format: "%.1f kW", kw)
    }

    /// "£0.59/kWh; other tariffs available" -> "£0.59/kWh"
    static func shortCost(_ cost: String) -> String {
        let first = cost.split(whereSeparator: { ";,(".contains($0) }).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? cost
        return first.count > 26 ? String(first.prefix(24)) + "…" : first
    }
}
