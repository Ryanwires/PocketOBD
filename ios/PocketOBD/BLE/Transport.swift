import Foundation

/// Something that carries newline-delimited text to and from the dongle.
protocol OBDTransport: AnyObject {
    var onLine: ((String) -> Void)? { get set }
    func send(_ line: String)
    func disconnect()
}

enum LinkStatus: Equatable {
    case off
    case unavailable(String)
    case scanning
    case connecting(String)
    case connected(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

struct DiscoveredDevice: Identifiable, Equatable {
    let id: UUID
    let name: String
    var rssi: Int
}
