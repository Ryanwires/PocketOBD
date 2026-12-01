import Charts
import SwiftUI

struct DashboardView: View {
    @Environment(VehicleStore.self) private var store
    @Binding var tab: AppTab

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    CarStateCard()
                    if store.monitors?.milOn == true || !store.stored.isEmpty {
                        checkEngineCard
                    }
                    HStack(spacing: 12) {
                        gauge(0x0C, title: "RPM", redline: 6500, tint: .orange)
                        gauge(0x0D, title: "Speed", tint: .blue)
                    }
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(tiles, id: \.pid) { t in
                            MetricTile(pid: t.pid, title: t.title, icon: t.icon, tint: t.tint)
                        }
                        BatteryTile()
                        if store.fuelEconomy != nil { EconomyTile() }
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Dashboard")
            .toolbar { StatusToolbar() }
        }
    }

    private var tiles: [(pid: UInt8, title: String, icon: String, tint: Color)] {
        let all: [(UInt8, String, String, Color)] = [
            (0x05, "Coolant", "thermometer.medium", .red),
            (0x04, "Engine load", "engine.combustion", .orange),
            (0x11, "Throttle", "pedal.accelerator", .green),
            (0x2F, "Fuel level", "fuelpump", .yellow),
            (0x0F, "Intake air", "wind", .teal),
            (0x5C, "Oil temp", "drop.halffull", .brown),
            (0x0B, "Manifold", "gauge.with.dots.needle.bottom.50percent", .purple),
            (0x0E, "Timing", "timer", .indigo),
            (0x10, "Air flow", "aqi.medium", .cyan),
            (0x46, "Outside", "sun.max", .mint),
        ]
        return all.filter { store.supported.contains($0.0) }.map { ($0.0, $0.1, $0.2, $0.3) }
    }

    @ViewBuilder
    private func gauge(_ pid: UInt8, title: String, redline: Double? = nil, tint: Color) -> some View {
        let def = PIDTable.byID[pid]!
        let m = store.measurement(pid)
        let range = def.displayRange(units: store.units)
        ArcGauge(title: title, value: m?.value, range: range,
              unit: m?.unit ?? def.quantity.convert(0, to: store.units).unit,
              redline: redline, tint: tint)
            .padding(12)
            .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }

    private var checkEngineCard: some View {
        Button {
            tab = .codes
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "engine.combustion.fill")
                    .font(.title)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Check engine light is on").font(.headline)
                    Text(store.stored.map(\.code).joined(separator: ", ").ifEmpty("Tap to read the codes"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding()
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}

/// Shows why there's no data yet (detecting, ignition off, reconnecting).
struct CarStateCard: View {
    @Environment(VehicleStore.self) private var store

    var body: some View {
        if let m = message {
            HStack(spacing: 12) {
                Image(systemName: m.icon).font(.title2).foregroundStyle(.secondary)
                Text(m.text).font(.subheadline)
                Spacer()
                if store.obdState == .detecting { ProgressView() }
            }
            .padding()
            .background(.background, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private var message: (icon: String, text: String)? {
        if case .connecting = store.link { return ("antenna.radiowaves.left.and.right.slash", "Reconnecting to the dongle…") }
        switch store.obdState {
        case .idle, .detecting: return ("magnifyingglass", "Detecting your car's OBD-II protocol…")
        case .nocar: return ("key.slash", "The car isn't answering. Turn the ignition on. Retrying…")
        case .ready: return store.supported.isEmpty ? ("list.bullet", "Asking the car what it supports…") : nil
        }
    }
}

struct ArcGauge: View {
    let title: String
    let value: Double?
    let range: ClosedRange<Double>
    let unit: String
    var redline: Double?
    var tint: Color = .accentColor

    private let sweep = 0.75  // 270°

    private var fraction: Double {
        guard let value else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }

    var body: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: sweep)
                .stroke(.quaternary, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(135))
            if let redline, redline < range.upperBound {
                let start = (redline - range.lowerBound) / (range.upperBound - range.lowerBound)
                Circle()
                    .trim(from: sweep * start, to: sweep)
                    .stroke(Color.red.opacity(0.35), style: StrokeStyle(lineWidth: 12, lineCap: .butt))
                    .rotationEffect(.degrees(135))
            }
            Circle()
                .trim(from: 0, to: sweep * fraction)
                .stroke(AngularGradient(colors: [tint.opacity(0.6), tint], center: .center,
                                        startAngle: .degrees(0), endAngle: .degrees(270 * max(fraction, 0.01))),
                        style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(135))
            VStack(spacing: 0) {
                Text(value.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? "—")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: value ?? 0))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            VStack {
                Spacer()
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .animation(.easeOut(duration: 0.3), value: fraction)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value.map { "\(Int($0)) \(unit)" } ?? "no data")
    }
}

struct MetricTile: View {
    @Environment(VehicleStore.self) private var store
    let pid: UInt8
    let title: String
    let icon: String
    let tint: Color

    var body: some View {
        let m = store.measurement(pid)
        TileShell(title: title, icon: icon, tint: tint, value: m?.text ?? "—", unit: m?.unit ?? "") {
            Sparkline(samples: store.readings[pid]?.history ?? [], tint: tint)
        }
    }
}

struct BatteryTile: View {
    @Environment(VehicleStore.self) private var store

    var body: some View {
        let v = store.batteryVoltage
        let note: String = {
            guard let v else { return "" }
            if v >= 13.2 { return "Charging" }
            if v >= 12.4 { return "Good" }
            if v >= 12.0 { return "Low" }
            return "Very low"
        }()
        TileShell(title: "Battery", icon: "minus.plus.batteryblock", tint: v.map { $0 < 12.0 ? .red : .green } ?? .gray,
                  value: v.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "—", unit: "V") {
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct EconomyTile: View {
    @Environment(VehicleStore.self) private var store

    var body: some View {
        let e = store.fuelEconomy
        let us = store.units == .us
        let (value, unit): (String, String) = {
            guard let e else { return ("—", "") }
            if e.perHour {
                return us ? ((e.value * 0.264172).formatted(.number.precision(.fractionLength(2))), "gal/h")
                          : (e.value.formatted(.number.precision(.fractionLength(1))), "L/h")
            }
            return us ? ((235.215 / max(e.value, 0.1)).formatted(.number.precision(.fractionLength(0))), "mpg")
                      : (e.value.formatted(.number.precision(.fractionLength(1))), "L/100km")
        }()
        TileShell(title: "Economy", icon: "leaf", tint: .green, value: value, unit: unit) {
            Text(e?.perHour == true ? "Idling" : "Instant").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct TileShell<Footer: View>: View {
    let title: String
    let icon: String
    let tint: Color
    let value: String
    let unit: String
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(.title, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
            footer.frame(height: 22)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

struct Sparkline: View {
    let samples: [Sample]
    var tint: Color = .accentColor

    var body: some View {
        let recent = Array(samples.suffix(60))
        Chart(recent, id: \.time) { s in
            LineMark(x: .value("t", s.time), y: .value("v", s.value))
                .interpolationMethod(.monotone)
                .foregroundStyle(tint)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: .automatic(includesZero: false))
        .opacity(recent.count > 1 ? 1 : 0)
    }
}

struct StatusToolbar: ToolbarContent {
    @Environment(VehicleStore.self) private var store
    @State private var showSettings = false

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showSettings = true
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    Image(systemName: "gearshape")
                }
            }
            .accessibilityLabel("Settings, \(store.obdState.rawValue)")
            .sheet(isPresented: $showSettings) { SettingsView() }
        }
    }

    private var color: Color {
        guard store.isConnected else { return .orange }
        switch store.obdState {
        case .ready: return .green
        case .nocar: return .red
        default: return .yellow
        }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
