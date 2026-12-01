import SwiftUI

@main
struct PocketOBDApp: App {
    @State private var store = VehicleStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
                .onAppear {
                    // `-demo` launch argument (Xcode scheme or simctl) starts straight in demo mode.
                    if ProcessInfo.processInfo.arguments.contains("-demo") { store.startDemo() }
                }
        }
    }
}

enum AppTab: Hashable {
    case dashboard, live, codes, vehicle
}

struct ContentView: View {
    @Environment(VehicleStore.self) private var store
    @State private var tab: AppTab = {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-tab"), i + 1 < args.count {
            return ["live": .live, "codes": .codes, "vehicle": .vehicle][args[i + 1]] ?? .dashboard
        }
        return .dashboard
    }()

    var body: some View {
        Group {
            if store.isConnected || isReconnecting {
                TabView(selection: $tab) {
                    DashboardView(tab: $tab)
                        .tabItem { Label("Dashboard", systemImage: "gauge.with.dots.needle.67percent") }
                        .tag(AppTab.dashboard)
                    LiveDataView()
                        .tabItem { Label("Live Data", systemImage: "waveform.path.ecg") }
                        .tag(AppTab.live)
                    CodesView()
                        .tabItem { Label("Codes", systemImage: "exclamationmark.triangle") }
                        .tag(AppTab.codes)
                        .badge(store.stored.count + store.pending.count)
                    VehicleView()
                        .tabItem { Label("Vehicle", systemImage: "car.side") }
                        .tag(AppTab.vehicle)
                }
            } else {
                ConnectView()
            }
        }
        .overlay(alignment: .top) { BannerView() }
    }

    /// Keep the tabs up while iOS re-establishes a dropped link.
    private var isReconnecting: Bool {
        if case .connecting = store.link, store.deviceName != nil { return true }
        return false
    }
}

struct BannerView: View {
    @Environment(VehicleStore.self) private var store

    var body: some View {
        if let text = store.banner {
            Text(text)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.thickMaterial, in: Capsule())
                .shadow(radius: 8, y: 2)
                .padding(.horizontal)
                .padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { store.banner = nil }
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(5))
                    withAnimation { store.banner = nil }
                }
        }
    }
}
