import Foundation

/// A pretend dongle + car that speaks the same line protocol as the firmware.
/// Lets you try the app (and the simulator) without hardware.
final class DemoTransport: OBDTransport {
    var onLine: ((String) -> Void)?

    private var timer: Timer?
    private var watch: [UInt8] = []
    private var interval: TimeInterval = 0.25
    private var lastPoll = Date.distantPast
    private var t: Double = 0
    private var coolant: Double = 22
    private var codes: [UInt16] = [0x0301, 0x0420]
    private var pending: [UInt16] = [0x0171]
    private var state = "idle"

    private let supported: [UInt8] = [0x01, 0x03, 0x04, 0x05, 0x06, 0x07, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10,
                                      0x11, 0x13, 0x14, 0x15, 0x1C, 0x1F, 0x21, 0x2F, 0x30, 0x31, 0x33, 0x3C,
                                      0x42, 0x44, 0x46, 0x49, 0x4D, 0x4E, 0x51, 0x5C]

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
    }

    deinit { timer?.invalidate() }

    func disconnect() {
        timer?.invalidate()
        timer = nil
    }

    func send(_ line: String) {
        let parts = line.uppercased().split(separator: " ", maxSplits: 1).map(String.init)
        guard let cmd = parts.first else { return }
        let arg = parts.count > 1 ? parts[1] : ""
        // Answer a little later, like a real round trip.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            self?.handle(cmd, arg)
        }
    }

    private func emit(_ s: String) { onLine?(s) }

    private func status() {
        let ready = state == "ready"
        emit(#"{"t":"status","st":"\#(state)","pn":\#(ready ? 6 : 0),"proto":"\#(ready ? "ISO 15765-4 CAN (11 bit, 500 kbps)" : "")","vb":\#(String(format: "%.2f", voltage)),"wake":"power-on","ecus":\#(ready ? #"["7E8","7E9"]"# : "[]")}"#)
    }

    private func handle(_ cmd: String, _ arg: String) {
        switch cmd {
        case "HELLO":
            emit(#"{"t":"hello","name":"PocketOBD","fw":"1.0.0-demo","hw":"Simulator"}"#)
            status()
        case "STATUS":
            status()
        case "CONNECT", "PROTO":
            state = "detecting"
            status()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.state = "ready"
                self?.status()
            }
        case "PIDS":
            emit(#"{"t":"sup","pids":[\#(supported.map(String.init).joined(separator: ","))]}"#)
        case "WATCH":
            let p = arg.split(separator: " ")
            watch = (p.first ?? "").split(separator: ",").compactMap { UInt8($0, radix: 16) }
            if p.count > 1, let ms = Double(p[1]) { interval = max(0.1, ms / 1000) }
        case "STOP":
            watch = []
        case "CLEAR":
            handle("REQ", "04")
        case "REQ":
            request(arg.filter { !$0.isWhitespace })
        default:
            emit(#"{"t":"err","msg":"Unknown command"}"#)
        }
    }

    private func respond(_ q: String, _ answers: [(String, [UInt8])]) {
        let r = answers.map { #"{"e":"\#($0.0)","d":"\#(Hex.string($0.1))"}"# }.joined(separator: ",")
        emit(#"{"t":"resp","q":"\#(q)","r":[\#(r)]}"#)
    }

    private func dtcBytes(_ list: [UInt16]) -> [UInt8] {
        [UInt8(list.count)] + list.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }

    private func request(_ q: String) {
        let b = Hex.bytes(q)
        guard let sid = b.first else { return }
        switch sid {
        case 0x01 where b.count >= 2:
            if let d = data(for: b[1]) { respond(q, [("7E8", [0x41, b[1]] + d)]) } else { respond(q, []) }
        case 0x02 where b.count >= 2:
            if b[1] == 0x02 {
                respond(q, [("7E8", [0x42, 0x02, 0x00] + (codes.isEmpty ? [0, 0] : [UInt8(codes[0] >> 8), UInt8(codes[0] & 0xFF)]))])
            } else if !codes.isEmpty, let d = data(for: b[1], frozen: true) {
                respond(q, [("7E8", [0x42, b[1], 0x00] + d)])
            } else {
                respond(q, [])
            }
        case 0x03: respond(q, [("7E8", [0x43] + dtcBytes(codes)), ("7E9", [0x43, 0x00])])
        case 0x07: respond(q, [("7E8", [0x47] + dtcBytes(pending))])
        case 0x0A: respond(q, [("7E8", [0x4A] + dtcBytes([]))])
        case 0x04:
            // (The real firmware refuses this while the engine is running; the demo always allows it.)
            codes = []
            pending = []
            respond(q, [("7E8", [0x44]), ("7E9", [0x44])])
        case 0x09 where b.count >= 2:
            switch b[1] {
            case 0x02: respond(q, [("7E8", [0x49, 0x02, 0x01] + Array("PKTOBD0DEMO000001".utf8))])
            case 0x04: respond(q, [("7E8", [0x49, 0x04, 0x01] + Array("DEMO-CAL-0042   ".utf8))])
            case 0x0A: respond(q, [("7E8", [0x49, 0x0A, 0x01] + Array("ECM-EngineControl\0\0\0".utf8))])
            default: respond(q, [])
            }
        default:
            emit(#"{"t":"err","msg":"Only OBD-II services 01-07, 09, 0A are allowed"}"#)
        }
    }

    // MARK: - Simulated engine

    private var voltage: Double { 14.1 + 0.15 * sin(t / 7) }

    private func value(_ pid: UInt8) -> Double? {
        let cruise = (sin(t / 9) + 1) / 2              // 0...1 slow speed changes
        let blip = max(0, sin(t * 1.3)) * 0.35         // throttle blips
        let throttle = min(100, 12 + 55 * cruise * 0.6 + 60 * blip)
        let speed = 20 + 90 * cruise
        let rpm = 750 + speed * 22 + throttle * 18
        switch pid {
        case 0x04: return min(100, 18 + throttle * 0.7)
        case 0x05: return coolant
        case 0x06: return 3 * sin(t * 2.1)
        case 0x07: return 2.3
        case 0x0B: return 30 + throttle * 0.7
        case 0x0C: return rpm
        case 0x0D: return speed
        case 0x0E: return 8 + 14 * (1 - throttle / 100)
        case 0x0F: return 31
        case 0x10: return 2.5 + rpm / 8000 * 45 * (0.3 + throttle / 140)
        case 0x11: return throttle
        case 0x1F: return t
        case 0x21: return 37
        case 0x2F: return 63
        case 0x30: return 12
        case 0x31: return 412
        case 0x33: return 101
        case 0x3C: return 380 + throttle * 3
        case 0x42: return voltage
        case 0x44: return 1.0
        case 0x46: return 18
        case 0x49: return throttle * 0.9
        case 0x4D: return 74
        case 0x4E: return 1925
        case 0x5C: return max(20, coolant - 6)
        default: return nil
        }
    }

    /// Encodes a value the way the car would send it.
    private func data(for pid: UInt8, frozen: Bool = false) -> [UInt8]? {
        func u8(_ v: Double) -> [UInt8] { [UInt8(max(0, min(255, v.rounded())))] }
        func u16(_ v: Double) -> [UInt8] { let x = UInt16(max(0, min(65535, v.rounded()))); return [UInt8(x >> 8), UInt8(x & 0xFF)] }
        switch pid {
        case 0x00: return [0xBE, 0x3F, 0xA8, 0x13]
        case 0x20: return [0x80, 0x07, 0xB0, 0x11]
        case 0x40: return [0xFE, 0xD0, 0x00, 0x00]
        case 0x01: return codes.isEmpty ? [0x00, 0x07, 0x65, 0x04] : [0x80 | UInt8(codes.count), 0x07, 0x65, 0x04]
        case 0x03: return [0x02, 0x00]
        case 0x13: return [0x03]
        case 0x14, 0x15: return [UInt8(90 + 70 * (sin(t * 6) + 1) / 2), 0x80]
        case 0x1C: return [0x01]
        case 0x51: return [0x01]
        default: break
        }
        guard let v = value(pid) else { return nil }
        let x = frozen ? frozenValue(pid, v) : v
        switch pid {
        case 0x04, 0x11, 0x2F, 0x49: return u8(x * 255 / 100)
        case 0x05, 0x0F, 0x46, 0x5C: return u8(x + 40)
        case 0x06, 0x07: return u8(x * 128 / 100 + 128)
        case 0x0B, 0x0D, 0x30, 0x33: return u8(x)
        case 0x0C: return u16(x * 4)
        case 0x0E: return u8((x + 64) * 2)
        case 0x10: return u16(x * 100)
        case 0x1F, 0x21, 0x31, 0x4D, 0x4E: return u16(x)
        case 0x3C: return u16((x + 40) * 10)
        case 0x42: return u16(x * 1000)
        case 0x44: return u16(x * 32768)
        default: return nil
        }
    }

    private func frozenValue(_ pid: UInt8, _ v: Double) -> Double {
        switch pid {
        case 0x0C: return 2140
        case 0x0D: return 72
        case 0x05: return 88
        case 0x04: return 46
        case 0x11: return 22
        default: return v
        }
    }

    private func tick() {
        t += 0.05
        coolant = min(91, coolant + 0.08)
        guard !watch.isEmpty, Date().timeIntervalSince(lastPoll) >= interval else { return }
        lastPoll = Date()
        let items = watch.compactMap { pid -> String? in
            guard let d = data(for: pid) else { return nil }
            return #""\#(String(format: "%02X", pid))":"\#(Hex.string(d))""#
        }
        emit(#"{"t":"live","ms":\#(Int(t * 1000)),"d":{\#(items.joined(separator: ","))}}"#)
    }
}
