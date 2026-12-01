import SwiftUI

struct VehicleView: View {
    @Environment(VehicleStore.self) private var store

    var body: some View {
        NavigationStack {
            List {
                Section("Vehicle") {
                    LabeledContent("VIN") {
                        if let vin = store.vin {
                            Text(vin).font(.body.monospaced()).textSelection(.enabled)
                        } else {
                            Text(store.isLoadingInfo ? "Reading…" : "Not reported").foregroundStyle(.secondary)
                        }
                    }
                    if let name = store.ecuName { LabeledContent("Engine computer", value: name) }
                    if let cal = store.calibrationID { LabeledContent("Calibration ID", value: cal) }
                    ForEach(store.info) { LabeledContent($0.label, value: $0.value) }
                }

                if let mon = store.monitors {
                    Section {
                        ForEach(mon.monitors) { m in
                            Label {
                                HStack {
                                    Text(m.name)
                                    Spacer()
                                    Text(m.complete ? "Ready" : "Not ready").foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: m.complete ? "checkmark.circle.fill" : "clock.badge.exclamationmark")
                                    .foregroundStyle(m.complete ? .green : .orange)
                            }
                        }
                    } header: {
                        Text("Emissions readiness")
                    } footer: {
                        Text(mon.incompleteCount == 0
                             ? "All supported self-tests have finished. Good to go for an emissions inspection."
                             : "\(mon.incompleteCount) self-test(s) haven't finished since codes were last cleared or the battery was disconnected. Normal driving completes them.")
                    }
                }

                Section("Connection") {
                    LabeledContent("Protocol", value: store.protocolName.ifEmpty("—"))
                    LabeledContent("Responding ECUs", value: store.ecus.joined(separator: ", ").ifEmpty("—"))
                    if let v = store.dongleVoltage {
                        LabeledContent("Battery at OBD port", value: "\(v.formatted(.number.precision(.fractionLength(2)))) V")
                    }
                    LabeledContent("Dongle firmware", value: store.firmware ?? "—")
                }
            }
            .navigationTitle("Vehicle")
            .refreshable {
                await store.loadVehicleInfo()
                await store.scanCodes()
            }
            .toolbar { StatusToolbar() }
        }
    }
}
