import SwiftUI
import ChargeCore

struct FiltersView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    ForEach(SpeedBand.allCases) { b in
                        Toggle(isOn: binding(b, in: \.speeds)) {
                            HStack(spacing: 10) {
                                Swatch(band: b, dark: scheme == .dark, size: 12)
                                Text(b.label)
                                Text(b.range).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Charger speed")
                } footer: {
                    Text(model.mode == .journey ? "On a journey, rapid and ultra-rapid are on by default: slower chargers add little range in a short stop." : "Colours match the map: darker means faster.")
                }

                Section {
                    ForEach(ConnectorGroup.allCases) { g in
                        Toggle(g.label, isOn: binding(g, in: \.connectors))
                    }
                } header: {
                    Text("Connector")
                } footer: {
                    Text("Leave all off to include any connector. Speed is checked for the connectors you pick.")
                }

                Section("Distance") {
                    if model.mode == .near {
                        Picker("Search within", selection: $model.radiusKm) {
                            ForEach([5, 10, 25], id: \.self) { Text("\($0) km").tag($0) }
                        }
                    } else {
                        Picker("Detour up to", selection: $model.corridorKm) {
                            ForEach([1, 3, 8], id: \.self) { Text("\($0) km off route").tag($0) }
                        }
                    }
                    Toggle("Toilets nearby", isOn: $model.needToilets)
                }
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Reset") {
                        model.speeds = model.mode == .journey ? SpeedBand.journeyDefault : SpeedBand.all
                        model.connectors = []
                        model.needToilets = false
                        model.radiusKm = 10
                        model.corridorKm = 3
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.large])
    }

    private func binding<T: Hashable>(_ value: T, in keyPath: ReferenceWritableKeyPath<AppModel, Set<T>>) -> Binding<Bool> {
        Binding(
            get: { model[keyPath: keyPath].contains(value) },
            set: { on in
                if on { model[keyPath: keyPath].insert(value) } else { model[keyPath: keyPath].remove(value) }
            })
    }
}
