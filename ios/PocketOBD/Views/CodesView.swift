import SwiftUI

struct CodesView: View {
    @Environment(VehicleStore.self) private var store
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            List {
                Section { summary }

                if store.lastScan != nil && store.allCodes.isEmpty {
                    Section {
                        Label("No trouble codes", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                            .font(.headline)
                    }
                }
                codeSection("Stored", footer: "Confirmed faults. These usually turn on the check-engine light.", store.stored)
                codeSection("Pending", footer: "Seen once but not confirmed yet. They may become stored codes.", store.pending)
                codeSection("Permanent", footer: "Cleared only by the car itself after it re-tests the system.", store.permanent)

                if let ff = store.freezeFrame {
                    Section {
                        ForEach(ff.items) { item in
                            if let def = PIDTable.byID[item.pid] {
                                LabeledContent(def.name) {
                                    if let t = def.text?(item.data) {
                                        Text(t)
                                    } else if let m = def.measurement(item.data, units: store.units) {
                                        Text("\(m.text) \(m.unit)").monospacedDigit()
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("Freeze frame" + (ff.code.map { " · \($0)" } ?? ""))
                    } footer: {
                        Text("A snapshot the engine computer saved when the code was set.")
                    }
                }

                if !store.stored.isEmpty || !store.pending.isEmpty || store.monitors?.milOn == true {
                    Section {
                        Button(role: .destructive) {
                            confirmClear = true
                        } label: {
                            HStack {
                                Label("Clear codes and check-engine light", systemImage: "trash")
                                if store.isClearing { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(store.isClearing || !store.isReady)
                    }
                }
            }
            .navigationTitle("Trouble Codes")
            .refreshable { await store.scanCodes() }
            .toolbar {
                StatusToolbar()
                ToolbarItem(placement: .topBarLeading) {
                    if store.isScanning {
                        ProgressView()
                    } else {
                        Button("Scan") { Task { await store.scanCodes() } }
                            .disabled(!store.isReady)
                    }
                }
            }
            .confirmationDialog("Clear trouble codes?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear codes", role: .destructive) { Task { await store.clearCodes() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This turns off the check-engine light and erases the freeze frame. Readiness monitors reset too, so the car can fail an emissions test until it's been driven for a while. Fix the cause first, and do this with the ignition on and the engine off.")
            }
        }
    }

    private var summary: some View {
        HStack(spacing: 14) {
            Image(systemName: store.monitors?.milOn == true ? "engine.combustion.fill" : "engine.combustion")
                .font(.largeTitle)
                .foregroundStyle(store.monitors?.milOn == true ? .orange : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.monitors?.milOn == true ? "Check engine light ON" : store.monitors == nil ? "Not scanned yet" : "Check engine light off")
                    .font(.headline)
                if let date = store.lastScan {
                    Text("Scanned \(date.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                } else if store.isScanning {
                    Text("Scanning…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func codeSection(_ title: String, footer: String, _ codes: [TroubleCode]) -> some View {
        if !codes.isEmpty {
            Section {
                ForEach(codes) { CodeRow(code: $0) }
            } header: {
                Text(title)
            } footer: {
                Text(footer)
            }
        }
    }
}

struct CodeRow: View {
    let code: TroubleCode

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(code.code)
                    .font(.headline.monospaced())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(tint.opacity(0.15), in: Capsule())
                    .foregroundStyle(tint)
                Spacer()
                Text("ECU \(code.ecu)").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Text(code.description).font(.subheadline)
            HStack {
                Text(code.system).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let url = URL(string: "https://www.google.com/search?q=\(code.code)+OBD2+code") {
                    Link(destination: url) {
                        Label("Look up", systemImage: "safari").font(.caption)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var tint: Color {
        switch code.kind {
        case .stored: return .orange
        case .pending: return .yellow
        case .permanent: return .red
        }
    }
}
