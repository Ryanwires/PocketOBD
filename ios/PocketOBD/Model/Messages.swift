import Foundation

// JSON lines sent by the dongle firmware (see firmware/PocketOBD/PocketOBD.ino).

struct Envelope: Decodable { let t: String }

struct HelloMessage: Decodable {
    let name: String?
    let fw: String?
    let hw: String?
}

struct StatusMessage: Decodable {
    let st: String
    let pn: Int?
    let proto: String?
    let vb: Double?
    let wake: String?
    let ecus: [String]?
}

struct SupportedMessage: Decodable { let pids: [Int] }

struct LiveMessage: Decodable {
    let ms: Int?
    let d: [String: String]
}

struct DropMessage: Decodable { let p: String }

struct ErrorMessage: Decodable { let msg: String }

struct ECUResponse: Decodable, Hashable {
    /// CAN ID of the ECU that answered, e.g. "7E8".
    let e: String
    /// Hex payload starting with the response service byte (e.g. "4302...").
    let d: String

    var ecu: String { e }
    var bytes: [UInt8] { Hex.bytes(d) }
}

struct ResponseMessage: Decodable {
    let q: String
    let r: [ECUResponse]
}

enum Hex {
    static func bytes(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(s.utf8.count / 2)
        var high: UInt8?
        for c in s.utf8 {
            let v: UInt8
            switch c {
            case 48...57: v = c - 48
            case 65...70: v = c - 55
            case 97...102: v = c - 87
            default: continue
            }
            if let h = high {
                out.append(h << 4 | v)
                high = nil
            } else {
                high = v
            }
        }
        return out
    }

    static func string(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }

    static func byte(_ s: String) -> UInt8? { UInt8(s, radix: 16) }
}

enum OBDError: LocalizedError {
    case notConnected
    case timeout
    case device(String)
    case noResponse

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Not connected to the dongle."
        case .timeout: return "The dongle didn't answer in time."
        case .device(let msg): return msg
        case .noResponse: return "The car didn't answer that request."
        }
    }
}
