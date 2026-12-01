import Charts
import SwiftUI

struct LiveDataView: View {
    @Environment(VehicleStore.self) private var store
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                if store.supported.isEmpty {
                    ContentUnavailableView("Waiting for the car", systemImage: "car",
                                           description: Text("Live values appear once the car reports which sensors it supports."))
                } else {
                    Section {
                        ForEach(streaming) { pid in
                            NavigationLink(value: pid.id) { LiveRow(pid: pid, streaming: true) }
                        }
                    } header: {
                        Text("Streaming")
                    } footer: {
                        Text("Dashboard values always stream. Pin more below; more values means a slower refresh.")
                    }
                    if !available.isEmpty {
                        Section("Available") {
                            ForEach(available) { pid in LiveRow(pid: pid, streaming: false) }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search sensors")
            .navigationTitle("Live Data")
            .navigationDestination(for: UInt8.self) { PIDDetailView(pid: $0) }
            .toolbar { StatusToolbar() }
        }
    }

    private var candidates: [PID] {
        PIDTable.all.filter { store.supported.contains($0.id) && !PIDTable.oneShot.contains($0.id) }
            .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.hex.contains(query.uppercased()) }
    }

    private var streaming: [PID] {
        let ids = Set(store.watchList)
        return candidates.filter { ids.contains($0.id) }
    }

    private var available: [PID] {
        let ids = Set(store.watchList)
        return candidates.filter { !ids.contains($0.id) }
    }
}

struct LiveRow: View {
    @Environment(VehicleStore.self) private var store
    let pid: PID
    let streaming: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(pid.name).font(.subheadline)
                Text("PID \(pid.hex)").font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if streaming {
                Sparkline(samples: store.readings[pid.id]?.history ?? [])
                    .frame(width: 60, height: 24)
                if let m = store.measurement(pid.id) {
                    Text("\(m.text) \(m.unit)")
                        .font(.body.monospacedDigit())
                        .contentTransition(.numericText())
                        .frame(minWidth: 70, alignment: .trailing)
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
            if !PIDTable.dashboard.contains(pid.id) {
                Button {
                    if store.pinned.contains(pid.id) { store.pinned.remove(pid.id) } else { store.pinned.insert(pid.id) }
                } label: {
                    Image(systemName: store.pinned.contains(pid.id) ? "pin.fill" : "pin")
                        .foregroundStyle(store.pinned.contains(pid.id) ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(store.pinned.contains(pid.id) ? "Stop streaming" : "Stream this value")
            }
        }
    }
}

struct PIDDetailView: View {
    @Environment(VehicleStore.self) private var store
    let pid: UInt8

    var body: some View {
        let def = PIDTable.byID[pid]!
        let history = store.readings[pid]?.history ?? []
        let converted = history.map { Sample(time: $0.time, value: def.quantity.convert($0.value, to: store.units).value) }
        let unit = def.quantity.convert(0, to: store.units).unit
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.measurement(pid).map { "\($0.text)" } ?? "—")
                        .font(.system(size: 52, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(unit).foregroundStyle(.secondary)
                }
                Chart(converted, id: \.time) { s in
                    LineMark(x: .value("Time", s.time), y: .value(unit, s.value))
                        .interpolationMethod(.monotone)
                    AreaMark(x: .value("Time", s.time), y: .value(unit, s.value))
                        .foregroundStyle(.linearGradient(colors: [Color.accentColor.opacity(0.25), .clear], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 220)
            }
            if let lo = converted.map(\.value).min(), let hi = converted.map(\.value).max() {
                let avg = converted.map(\.value).reduce(0, +) / Double(converted.count)
                Section("Last \(converted.count) samples") {
                    LabeledContent("Minimum", value: "\(lo.formatted(.number.precision(.fractionLength(1)))) \(unit)")
                    LabeledContent("Average", value: "\(avg.formatted(.number.precision(.fractionLength(1)))) \(unit)")
                    LabeledContent("Maximum", value: "\(hi.formatted(.number.precision(.fractionLength(1)))) \(unit)")
                }
            }
            Section("Raw") {
                LabeledContent("PID", value: "01 \(def.hex)")
                LabeledContent("Last bytes", value: Hex.string(store.readings[pid]?.data ?? []))
                    .font(.body.monospaced())
            }
        }
        .navigationTitle(def.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
