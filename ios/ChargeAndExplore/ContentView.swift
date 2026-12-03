import MapKit
import SwiftUI
import ChargeCore

/// Full-screen map with a draggable sheet (search → results → charger), like Apple Maps.
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        MapScreen()
            .sheet(isPresented: .constant(true)) {
                SheetRoot()
                    .presentationDetents([.height(SheetDetents.peek), .medium, .large], selection: $model.detent)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                    .presentationDragIndicator(.visible)
                    .interactiveDismissDisabled()
            }
            .task {
                await model.loadMeta()
                #if DEBUG
                await model.runDemoIfRequested()
                #endif
            }
    }
}

struct SheetRoot: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            Group {
                switch model.phase {
                case .editing: SearchView()
                case .results: ResultsView()
                }
            }
            .navigationDestination(for: String.self) { id in ChargerDetailView(id: id) }
        }
    }
}

struct MapScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    private var dark: Bool { scheme == .dark || model.mapLook == .satellite }

    var body: some View {
        @Bindable var model = model
        Map(position: $model.camera, selection: $model.mapSelection) {
            UserAnnotation()

            if let j = model.journey {
                MapPolyline(j.route.polyline)
                    .stroke(dark ? Color.white.opacity(0.75) : Color(hex: 0x334155).opacity(0.7), lineWidth: 5)
                Annotation("Start", coordinate: j.from, anchor: .center) { EndpointMarker(label: "A") }
                Annotation("Destination", coordinate: j.to, anchor: .center) { EndpointMarker(label: "B") }
            } else if let o = model.origin, !model.placeIsMyLocation {
                Annotation("Search point", coordinate: o, anchor: .center) { SearchPointMarker() }
                    .annotationTitles(.hidden)
            }

            ForEach(model.mapDots) { r in
                Annotation(r.charger.title, coordinate: r.charger.coordinate.cl, anchor: .center) {
                    Circle()
                        .fill(SpeedPalette.fill(r.match.band, dark: dark))
                        .frame(width: 11, height: 11)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                }
                .annotationTitles(.hidden)
                .tag(r.id)
            }

            ForEach(Array(model.listed.enumerated()), id: \.element.id) { i, r in
                Annotation(r.charger.title, coordinate: r.charger.coordinate.cl, anchor: .center) {
                    NumberedPin(number: i + 1, band: r.match.band, dark: dark, active: model.selectedID == r.id)
                }
                .annotationTitles(.hidden)
                .tag(r.id)
            }

            if let s = model.selected {
                MapCircle(center: s.charger.coordinate.cl, radius: model.walkRadius)
                    .foregroundStyle(Color.accentColor.opacity(0.08))
                    .stroke(Color.accentColor.opacity(0.8), lineWidth: 1.5)
                ForEach(Array(s.activities.enumerated()), id: \.offset) { _, p in
                    Annotation(p.name ?? p.category.label, coordinate: p.coordinate.cl, anchor: .center) {
                        Text(p.category.emoji)
                            .font(.system(size: 14))
                            .frame(width: 28, height: 28)
                            .background(.white, in: Circle())
                            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    }
                    .annotationTitles(.hidden)
                }
            }
        }
        .mapStyle(model.mapLook == .satellite
                  ? .hybrid(elevation: .flat, pointsOfInterest: .excludingAll)
                  : .standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControls {
            MapUserLocationButton()
            MapCompass()
            MapScaleView()
        }
        .overlay(alignment: .topLeading) {
            SpeedKey(dark: dark)
                .padding(.leading, 12)
                .padding(.top, 6)
        }
        .overlay(alignment: .topTrailing) {
            Button {
                model.mapLook = model.mapLook == .standard ? .satellite : .standard
            } label: {
                Image(systemName: model.mapLook == .standard ? "globe.europe.africa.fill" : "map.fill")
                    .font(.system(size: 17))
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
            .accessibilityLabel(model.mapLook == .standard ? "Show satellite map" : "Show standard map")
            .padding(.trailing, 8)
            .padding(.top, 110)
        }
    }
}

struct NumberedPin: View {
    let number: Int
    let band: SpeedBand
    let dark: Bool
    let active: Bool

    var body: some View {
        Text("\(number)")
            .font(.system(size: 12, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(SpeedPalette.ink(band, dark: dark))
            .frame(width: 28, height: 28)
            .background(SpeedPalette.fill(band, dark: dark), in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 3).padding(-4).opacity(active ? 1 : 0))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1.5)
            .scaleEffect(active ? 1.25 : 1)
            .animation(.snappy, value: active)
    }
}

struct EndpointMarker: View {
    let label: String
    var body: some View {
        Text(label)
            .font(.system(size: 12, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(Color(hex: 0x1F2937), in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1.5)
    }
}

struct SearchPointMarker: View {
    var body: some View {
        Image(systemName: "mappin.circle.fill")
            .font(.system(size: 26))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, Color(hex: 0x1F2937))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1.5)
    }
}

/// One-line speed key over the map.
struct SpeedKey: View {
    let dark: Bool
    var body: some View {
        HStack(spacing: 9) {
            ForEach(SpeedBand.allCases) { b in
                HStack(spacing: 4) {
                    Swatch(band: b, dark: dark, size: 8)
                    Text(b == .ultra ? "Ultra" : b.label)
                }
            }
        }
        .font(.caption2.weight(.medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Charger speed key: slow, fast, rapid, ultra-rapid, unknown, from light to dark")
    }
}
