import Foundation
import Observation

struct Sample: Hashable {
    let time: Date
    let value: Double
}

struct Reading {
    var data: [UInt8]
    var value: Double?
    var updated: Date
    var history: [Sample]
}

struct ConsoleLine: Identifiable {
    enum Direction { case sent, received, info }
    let id = UUID()
    let direction: Direction
    let text: String
    let time = Date()
}

struct InfoItem: Identifiable {
    let label: String
    let value: String
    var id: String { label }
}

enum OBDState: String {
    case idle, detecting, ready, nocar
}

/// Everything the app knows about the dongle and the car. Lives on the main actor.
@MainActor
@Observable
final class VehicleStore {
    // Link
    var link: LinkStatus = .off
    var devices: [DiscoveredDevice] = []
    private(set) var isDemo = false
    var banner: String?

    // Dongle
    var deviceName: String?
    var firmware: String?
    var obdState: OBDState = .idle
    var protocolName = ""
    var ecus: [String] = []
    var dongleVoltage: Double?

    // Live data
    var supported: Set<UInt8> = []
    var readings: [UInt8: Reading] = [:]
    var pinned: Set<UInt8> {
        didSet {
            UserDefaults.standard.set(pinned.map(Int.init), forKey: "pinnedPIDs")
            updateWatch()
        }
    }

    // Diagnostics
    var stored: [TroubleCode] = []
    var pending: [TroubleCode] = []
    var permanent: [TroubleCode] = []
    var monitors: MonitorStatus?
    var freezeFrame: FreezeFrame?
    var lastScan: Date?
    var isScanning = false
    var isClearing = false

    // Vehicle info
    var vin: String?
    var ecuName: String?
    var calibrationID: String?
    var info: [InfoItem] = []
    var isLoadingInfo = false

    var console: [ConsoleLine] = []

    var units: UnitSystem {
        didSet { UserDefaults.standard.set(units.rawValue, forKey: "units") }
    }

    var isConnected: Bool { link.isConnected }
    var isReady: Bool { isConnected && obdState == .ready }
    var allCodes: [TroubleCode] { stored + pending + permanent }

    private let ble = BLETransport()
    private var transport: OBDTransport?
    private var waiting: [(id: UUID, key: String, cont: CheckedContinuation<[ECUResponse], Error>)] = []
    private var sentWatch = ""
    private var retryTask: Task<Void, Never>?
    private var didInitialLoad = false

    init() {
        units = UnitSystem(rawValue: UserDefaults.standard.string(forKey: "units") ?? "") ??
            (Locale.current.measurementSystem == .us ? .us : .metric)
        pinned = Set((UserDefaults.standard.array(forKey: "pinnedPIDs") as? [Int] ?? [0x06, 0x07, 0x0B, 0x0E]).map(UInt8.init))

        // CoreBluetooth calls back on the main queue.
        ble.onLine = { [weak self] line in MainActor.assumeIsolated { self?.handle(line) } }
        ble.onStatus = { [weak self] status in MainActor.assumeIsolated { self?.linkChanged(status) } }
        ble.onDevices = { [weak self] list in MainActor.assumeIsolated { self?.devices = list } }
        ble.onError = { [weak self] msg in MainActor.assumeIsolated { self?.banner = msg } }
    }

    // MARK: - Connection

    func startScanning() {
        guard !isDemo else { return }
        ble.startScan()
    }

    func connect(_ device: DiscoveredDevice) { ble.connect(device.id) }

    func disconnect() {
        if isDemo {
            transport?.disconnect()
            isDemo = false
            transport = nil
            linkChanged(.off)
        } else {
            ble.disconnect()
        }
    }

    func forgetDevice() {
        ble.forgetDevice()
        disconnect()
    }

    var rememberedDevice: UUID? { ble.rememberedDevice }

    func startDemo() {
        ble.stopScan()
        let demo = DemoTransport()
        demo.onLine = { [weak self] line in MainActor.assumeIsolated { self?.handle(line) } }
        transport = demo
        isDemo = true
        linkChanged(.connected("Demo car"))
    }

    private func linkChanged(_ status: LinkStatus) {
        link = status
        if case .connected = status {
            if !isDemo { transport = ble }
            reset(keepCar: true)
            didInitialLoad = false
            log(.info, "connected")
            send("HELLO")
        } else {
            sentWatch = ""
            failAll(OBDError.notConnected)
            if status == .off { obdState = .idle }
        }
    }

    private func reset(keepCar: Bool) {
        sentWatch = ""
        obdState = .idle
        if !keepCar {
            supported = []
            readings = [:]
        }
    }

    // MARK: - Incoming lines

    private func handle(_ line: String) {
        log(.received, line)
        guard let data = line.data(using: .utf8),
              let env = try? JSONDecoder().decode(Envelope.self, from: data) else { return }
        let dec = JSONDecoder()
        switch env.t {
        case "hello":
            if let m = try? dec.decode(HelloMessage.self, from: data) {
                deviceName = m.name
                firmware = m.fw
            }
        case "status":
            if let m = try? dec.decode(StatusMessage.self, from: data) { statusChanged(m) }
        case "sup":
            if let m = try? dec.decode(SupportedMessage.self, from: data) {
                supported = Set(m.pids.compactMap { UInt8(exactly: $0) })
                updateWatch(force: true)
                initialLoad()
            }
        case "live":
            if let m = try? dec.decode(LiveMessage.self, from: data) { liveUpdate(m) }
        case "drop":
            if let m = try? dec.decode(DropMessage.self, from: data), let pid = Hex.byte(m.p) {
                supported.remove(pid)
                log(.info, "car stopped answering PID \(m.p); removed from the watch list")
            }
        case "resp":
            if let m = try? dec.decode(ResponseMessage.self, from: data) { resolve(m) }
        case "err":
            if let m = try? dec.decode(ErrorMessage.self, from: data) {
                if !waiting.isEmpty {
                    let w = waiting.removeFirst()
                    w.cont.resume(throwing: OBDError.device(m.msg))
                } else {
                    banner = m.msg
                }
            }
        default:
            break
        }
    }

    private func statusChanged(_ m: StatusMessage) {
        let previous = obdState
        obdState = OBDState(rawValue: m.st) ?? .idle
        if let v = m.vb, v > 1 { dongleVoltage = v }
        if let p = m.proto, !p.isEmpty { protocolName = p }
        if let e = m.ecus, !e.isEmpty { ecus = e }

        switch obdState {
        case .idle:
            send("CONNECT")
        case .ready:
            retryTask?.cancel()
            if previous != .ready {
                if supported.isEmpty { send("PIDS") } else { updateWatch(force: true) }
            }
        case .nocar:
            scheduleRetry()
        case .detecting:
            break
        }
    }

    private func scheduleRetry() {
        guard retryTask == nil else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, !Task.isCancelled else { return }
            self.retryTask = nil
            if self.isConnected && self.obdState == .nocar { self.send("CONNECT") }
        }
    }

    private func liveUpdate(_ m: LiveMessage) {
        let now = Date()
        for (key, hex) in m.d {
            guard let pid = Hex.byte(key) else { continue }
            let bytes = Hex.bytes(hex)
            let value = PIDTable.byID[pid]?.decode(bytes)
            var r = readings[pid] ?? Reading(data: bytes, value: value, updated: now, history: [])
            r.data = bytes
            r.value = value
            r.updated = now
            if let value {
                r.history.append(Sample(time: now, value: value))
                if r.history.count > 300 { r.history.removeFirst(r.history.count - 300) }
            }
            readings[pid] = r
        }
    }

    // MARK: - Watch list

    /// PIDs streamed continuously: dashboard ones first, then the user's pinned ones.
    var watchList: [UInt8] {
        let dash = PIDTable.dashboard.filter { supported.contains($0) }
        let extra = pinned.subtracting(dash).filter { supported.contains($0) && !PIDTable.oneShot.contains($0) }.sorted()
        return Array((dash + extra).prefix(24))
    }

    func updateWatch(force: Bool = false) {
        guard isReady, !supported.isEmpty else { return }
        let list = watchList
        let cmd = list.isEmpty ? "STOP" : "WATCH " + list.map { String(format: "%02X", $0) }.joined(separator: ",") + " 100"
        if force || cmd != sentWatch {
            sentWatch = cmd
            send(cmd)
        }
    }

    // MARK: - Requests

    func send(_ line: String) {
        log(.sent, line)
        transport?.send(line)
    }

    /// Sends a raw OBD request (hex, e.g. "03" or "0902") and waits for the answers.
    func request(_ hex: String, timeout: Double = 8) async throws -> [ECUResponse] {
        guard transport != nil, isConnected else { throw OBDError.notConnected }
        let key = hex.uppercased().filter { !$0.isWhitespace }
        let id = UUID()
        return try await withCheckedThrowingContinuation { cont in
            waiting.append((id, key, cont))
            send("REQ \(key)")
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard let self, let i = self.waiting.firstIndex(where: { $0.id == id }) else { return }
                let w = self.waiting.remove(at: i)
                w.cont.resume(throwing: OBDError.timeout)
            }
        }
    }

    private func resolve(_ m: ResponseMessage) {
        guard let i = waiting.firstIndex(where: { $0.key == m.q.uppercased() }) else { return }
        let w = waiting.remove(at: i)
        w.cont.resume(returning: m.r)
    }

    private func failAll(_ error: Error) {
        let all = waiting
        waiting.removeAll()
        for w in all { w.cont.resume(throwing: error) }
    }

    /// Reads one PID once and returns its data bytes (after the 41 xx header).
    func readPID(_ pid: UInt8) async -> [UInt8]? {
        guard let resp = try? await request(String(format: "01%02X", pid)) else { return nil }
        for r in resp {
            let b = r.bytes
            if b.count > 2, b[0] == 0x41, b[1] == pid { return Array(b.dropFirst(2)) }
        }
        return nil
    }

    // MARK: - Trouble codes

    private func initialLoad() {
        guard !didInitialLoad else { return }
        didInitialLoad = true
        Task {
            await scanCodes()
            await loadVehicleInfo()
        }
    }

    func scanCodes() async {
        guard isConnected, !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        do {
            stored = TroubleCode.parse(try await request("03"), kind: .stored)
            pending = TroubleCode.parse(try await request("07"), kind: .pending)
            permanent = TroubleCode.parse((try? await request("0A")) ?? [], kind: .permanent)
            if let d = await readPID(0x01) { monitors = MonitorStatus(d) }
            freezeFrame = stored.isEmpty ? nil : await readFreezeFrame()
            lastScan = Date()
        } catch {
            banner = error.localizedDescription
        }
    }

    private func readFreezeFrame() async -> FreezeFrame? {
        var code: String?
        if let r = try? await request("020200"), let b = r.first?.bytes, b.count >= 5, b[0] == 0x42 {
            if b[3] != 0 || b[4] != 0 { code = TroubleCode.decode(b[3], b[4]) }
        }
        var items: [FreezeFrame.Item] = []
        for pid in FreezeFrame.pids where supported.contains(pid) {
            guard let resp = try? await request(String(format: "02%02X00", pid)) else { continue }
            for r in resp {
                let b = r.bytes
                if b.count > 3, b[0] == 0x42, b[1] == pid {
                    items.append(FreezeFrame.Item(pid: pid, data: Array(b.dropFirst(3))))
                    break
                }
            }
        }
        return code == nil && items.isEmpty ? nil : FreezeFrame(code: code, items: items)
    }

    func clearCodes() async {
        guard isConnected else { return }
        isClearing = true
        defer { isClearing = false }
        do {
            let r = try await request("04")
            if r.contains(where: { $0.bytes.first == 0x44 }) {
                banner = "Trouble codes cleared."
            } else if let neg = r.first?.bytes, neg.first == 0x7F {
                banner = "The car refused to clear codes (it usually wants ignition on, engine off)."
            } else {
                banner = "No ECU confirmed the clear."
            }
        } catch {
            banner = error.localizedDescription
        }
        await scanCodes()
    }

    // MARK: - Vehicle info

    func loadVehicleInfo() async {
        guard isConnected, !isLoadingInfo else { return }
        isLoadingInfo = true
        defer { isLoadingInfo = false }
        vin = await readText("0902", pid: 0x02).map { String($0.suffix(17)) }
        calibrationID = await readText("0904", pid: 0x04)
        ecuName = await readText("090A", pid: 0x0A)

        var items: [InfoItem] = []
        for pid: UInt8 in [0x1C, 0x51, 0xA6, 0x31, 0x4E, 0x30, 0x21, 0x4D] where supported.contains(pid) {
            guard let def = PIDTable.byID[pid], let d = await readPID(pid) else { continue }
            if let t = def.text?(d) {
                items.append(InfoItem(label: def.name, value: t))
            } else if let m = def.measurement(d, units: units) {
                items.append(InfoItem(label: def.name, value: "\(m.text) \(m.unit)"))
            }
        }
        info = items
    }

    /// Mode 09 text answers: [49, pid, count, ASCII...]
    private func readText(_ req: String, pid: UInt8) async -> String? {
        guard let resp = try? await request(req) else { return nil }
        for r in resp {
            let b = r.bytes
            guard b.count > 3, b[0] == 0x49, b[1] == pid else { continue }
            let chars = b.dropFirst(3).filter { $0 >= 0x20 && $0 < 0x7F }
            let s = String(decoding: chars, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { return s }
        }
        return nil
    }

    // MARK: - Helpers

    func value(_ pid: UInt8) -> Double? { readings[pid]?.value }

    func measurement(_ pid: UInt8) -> Measurement? {
        guard let def = PIDTable.byID[pid], let v = readings[pid]?.value else { return nil }
        return def.quantity.convert(v, to: units)
    }

    /// Battery voltage: the car's own reading if available, otherwise the dongle's ADC.
    var batteryVoltage: Double? { value(0x42) ?? dongleVoltage }

    /// Instant fuel economy in L/100 km (moving) or L/h (idle).
    var fuelEconomy: (value: Double, perHour: Bool)? {
        let speed = value(0x0D) ?? 0
        var litresPerHour = value(0x5E)
        if litresPerHour == nil, let maf = value(0x10) {
            litresPerHour = maf * 3600 / (14.7 * 745)  // gasoline: AFR 14.7, 745 g/L
        }
        guard let lph = litresPerHour else { return nil }
        if speed < 3 { return (lph, true) }
        return (lph / speed * 100, false)
    }

    private func log(_ dir: ConsoleLine.Direction, _ text: String) {
        console.append(ConsoleLine(direction: dir, text: text))
        if console.count > 400 { console.removeFirst(console.count - 400) }
    }
}
