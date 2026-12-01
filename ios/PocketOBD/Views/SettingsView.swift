import SwiftUI

struct SettingsView: View {
    @Environment(VehicleStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section("Units") {
                    Picker("Units", selection: $store.units) {
                        ForEach(UnitSystem.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Dongle") {
                    LabeledContent("Status", value: statusText)
                    LabeledContent("Name", value: store.deviceName ?? "—")
                    LabeledContent("Firmware", value: store.firmware ?? "—")
                    Button("Re-detect car protocol") { store.send("CONNECT") }
                        .disabled(!store.isConnected)
                    Button(store.isDemo ? "Exit demo mode" : "Disconnect", role: .destructive) {
                        store.disconnect()
                        dismiss()
                    }
                    if !store.isDemo && store.rememberedDevice != nil {
                        Button("Forget this dongle", role: .destructive) {
                            store.forgetDevice()
                            dismiss()
                        }
                    }
                }

                Section {
                    NavigationLink("Raw console") { ConsoleView() }
                } footer: {
                    Text("Talk to the dongle directly, e.g. REQ 0100 or REQ 0902.")
                }

                Section("About") {
                    Text("PocketOBD reads standard OBD-II data over CAN (most cars from 2008 on in the US, 2004+ in the EU). It only sends read-only diagnostic requests, plus clear-codes when you ask.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private var statusText: String {
        switch store.obdState {
        case .ready: return "Talking to car"
        case .detecting: return "Detecting protocol"
        case .nocar: return "Car not responding"
        case .idle: return store.isConnected ? "Connected" : "Disconnected"
        }
    }
}

struct ConsoleView: View {
    @Environment(VehicleStore.self) private var store
    @State private var input = ""
    @State private var hideLive = true

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List(lines) { line in
                    HStack(alignment: .top, spacing: 6) {
                        Text(prefix(line.direction)).foregroundStyle(color(line.direction))
                        Text(line.text).textSelection(.enabled)
                    }
                    .font(.caption.monospaced())
                    .id(line.id)
                }
                .listStyle(.plain)
                .onChange(of: store.console.count) {
                    if let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            HStack {
                TextField("Command, e.g. REQ 0100", text: $input)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    .onSubmit(send)
                Button("Send", action: send).disabled(input.isEmpty || !store.isConnected)
            }
            .padding()
            .background(.bar)
        }
        .navigationTitle("Console")
        .toolbar {
            Toggle(isOn: $hideLive) { Image(systemName: "line.3.horizontal.decrease.circle") }
                .accessibilityLabel("Hide live data lines")
        }
    }

    private var lines: [ConsoleLine] {
        hideLive ? store.console.filter { !$0.text.hasPrefix("{\"t\":\"live\"") && !$0.text.hasPrefix("{\"t\":\"status\"") } : store.console
    }

    private func send() {
        guard !input.isEmpty else { return }
        store.send(input.trimmingCharacters(in: .whitespaces))
        input = ""
    }

    private func prefix(_ d: ConsoleLine.Direction) -> String {
        switch d { case .sent: return ">"; case .received: return "<"; case .info: return "•" }
    }

    private func color(_ d: ConsoleLine.Direction) -> Color {
        switch d { case .sent: return .blue; case .received: return .green; case .info: return .secondary }
    }
}
