import SwiftUI

struct ConnectView: View {
    @Environment(VehicleStore.self) private var store

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    header
                    deviceSection
                    tips
                    Button {
                        store.startDemo()
                    } label: {
                        Label("Try demo mode", systemImage: "play.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .padding(24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .task { store.startScanning() }
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "car.side.front.open")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(.tint)
                .symbolEffect(.pulse, options: .repeating, isActive: isSearching)
                .padding(.top, 32)
            Text("PocketOBD")
                .font(.largeTitle.bold())
            Text(statusText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    @ViewBuilder
    private var deviceSection: some View {
        if !store.devices.isEmpty {
            VStack(spacing: 10) {
                ForEach(store.devices) { device in
                    Button {
                        store.connect(device)
                    } label: {
                        HStack {
                            Image(systemName: "dot.radiowaves.left.and.right")
                            VStack(alignment: .leading) {
                                Text(device.name).font(.headline)
                                Text(device.id == store.rememberedDevice ? "Your dongle" : "Tap to connect")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            SignalBars(rssi: device.rssi)
                        }
                        .padding()
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                }
            }
        } else if isSearching {
            ProgressView()
        }
    }

    private var tips: some View {
        VStack(alignment: .leading, spacing: 14) {
            Tip(icon: "powerplug", text: "Plug the dongle into the OBD-II port, usually under the dashboard by the steering column.")
            Tip(icon: "key", text: "Turn the ignition on. The engine can stay off for reading codes.")
            Tip(icon: "lock", text: "The first time you connect, your iPhone asks for the 6-digit passkey set in the firmware.")
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    private var isSearching: Bool {
        switch store.link {
        case .scanning, .connecting: return true
        default: return false
        }
    }

    private var statusText: String {
        switch store.link {
        case .off: return "Starting Bluetooth…"
        case .unavailable(let why): return why
        case .scanning: return store.devices.isEmpty ? "Looking for your dongle…" : "Found a dongle nearby."
        case .connecting(let name): return "Connecting to \(name)…"
        case .connected(let name): return "Connected to \(name)"
        }
    }
}

private struct Tip: View {
    let icon: String
    let text: String

    var body: some View {
        Label {
            Text(text).font(.subheadline)
        } icon: {
            Image(systemName: icon).foregroundStyle(.tint)
        }
    }
}

struct SignalBars: View {
    let rssi: Int

    var body: some View {
        let level = rssi == 0 ? 3 : rssi > -60 ? 3 : rssi > -75 ? 2 : 1
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...3, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i <= level ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: 4, height: CGFloat(4 + i * 4))
            }
        }
        .accessibilityLabel("Signal \(level) of 3")
    }
}
