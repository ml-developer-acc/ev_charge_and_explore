import SwiftUI
import ChargeCore

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focus: Field?
    @State private var showFilters = false

    enum Field { case place, from, to }

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header

                Picker("Search type", selection: $model.mode) {
                    ForEach(SearchMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)

                if model.mode == .near {
                    LocationField(title: "Where are you?", placeholder: "Town, postcode or address",
                                  text: $model.placeText, usesMyLocation: $model.placeIsMyLocation)
                        .focused($focus, equals: .place)
                        .submitLabel(.search)
                        .onSubmit(find)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        LocationField(title: "From", placeholder: "Start: town, postcode or address",
                                      text: $model.fromText, usesMyLocation: $model.fromIsMyLocation)
                            .focused($focus, equals: .from)
                            .submitLabel(.next)
                            .onSubmit { focus = .to }
                        LocationField(title: "To", placeholder: "Destination", text: $model.toText, usesMyLocation: nil)
                            .focused($focus, equals: .to)
                            .submitLabel(.search)
                            .onSubmit(find)
                        LabeledRow(title: "Stop") {
                            Picker("Stop", selection: $model.stopWindow) {
                                ForEach(StopWindow.allCases) { Text($0.label).tag($0) }
                            }
                        }
                    }
                }

                LabeledRow(title: "Stopping for") {
                    Picker("Stopping for", selection: $model.dwell) {
                        ForEach(Dwell.options, id: \.self) { Text(Dwell.label($0)).tag($0) }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("While you charge").font(.subheadline.weight(.semibold))
                    FlowLayout(spacing: 8) {
                        ForEach(model.activityCategories) { c in
                            Chip(title: "\(c.emoji) \(c.label)", isOn: model.activities.contains(c.key)) {
                                if model.activities.contains(c.key) { model.activities.remove(c.key) } else { model.activities.insert(c.key) }
                            }
                        }
                    }
                    if model.activityCategories.isEmpty && model.errorMessage == nil {
                        ProgressView().padding(.vertical, 4)
                    }
                }

                Button { showFilters = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                        Text("Filters").fontWeight(.semibold)
                        if !model.activeFilters.isEmpty {
                            Text("\(model.activeFilters.count)")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Color.accentColor, in: Capsule())
                        }
                        Text(model.activeFilters.isEmpty
                             ? (model.mode == .journey ? "Rapid & ultra-rapid" : "All speeds & connectors")
                             : model.activeFilters.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .font(.subheadline)
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)

                if let err = model.errorMessage {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                }

                Button(action: find) {
                    HStack(spacing: 8) {
                        if model.isLoading { ProgressView().tint(.white) }
                        Text(model.isLoading ? model.loadingText : "Find chargers")
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.isLoading)

                Credits()
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showFilters) { FiltersView() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 0) {
                Text("Charge & Explore").font(.headline)
                Text("Chargers with something worth doing nearby").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 6)
    }

    private func find() {
        focus = nil
        Task { await model.search() }
    }
}

/// A text field with an optional "use my location" button.
struct LocationField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var usesMyLocation: Binding<Bool>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: usesMyLocation?.wrappedValue == true ? "location.fill" : "magnifyingglass")
                        .foregroundStyle(usesMyLocation?.wrappedValue == true ? Color.accentColor : .secondary)
                    TextField(placeholder, text: $text)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .onChange(of: text) { _, new in
                            if new != "Current location" { usesMyLocation?.wrappedValue = false }
                        }
                    if !text.isEmpty {
                        Button { text = ""; usesMyLocation?.wrappedValue = false } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }
                        .accessibilityLabel("Clear")
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))

                if let mine = usesMyLocation {
                    Button {
                        mine.wrappedValue = true
                        text = "Current location"
                    } label: {
                        Image(systemName: "location")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .accessibilityLabel("Use my current location")
                }
            }
        }
    }
}

/// A label on the left and a menu picker on the right, in a rounded row.
struct LabeledRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold))
            Spacer()
            content.pickerStyle(.menu).tint(.primary).lineLimit(1).fixedSize()
        }
        .padding(.leading, 12)
        .frame(minHeight: 44)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct Credits: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let info = model.dataInfo {
                Text("\(info.chargers.formatted()) UK charger sites")
            }
            Text("Chargers: Open Charge Map, OpenStreetMap contributors · Places: OpenStreetMap contributors · Live status: MFG EV Power, Clenergy EV open data")
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }
}
