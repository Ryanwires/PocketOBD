import CoreBluetooth
import Foundation

/// CoreBluetooth link to the PocketOBD dongle.
/// All callbacks arrive on the main queue.
final class BLETransport: NSObject, OBDTransport {
    // Keep in sync with firmware/PocketOBD/ble_link.h
    static let serviceUUID = CBUUID(string: "4F42D001-7C1A-4B8E-9E2D-5A6B7C8D9E0F")
    static let rxUUID = CBUUID(string: "4F42D002-7C1A-4B8E-9E2D-5A6B7C8D9E0F")  // phone -> dongle
    static let txUUID = CBUUID(string: "4F42D003-7C1A-4B8E-9E2D-5A6B7C8D9E0F")  // dongle -> phone

    var onLine: ((String) -> Void)?
    var onStatus: ((LinkStatus) -> Void)?
    var onDevices: (([DiscoveredDevice]) -> Void)?
    var onError: ((String) -> Void)?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?
    private var buffer = Data()
    private var found: [UUID: (peripheral: CBPeripheral, device: DiscoveredDevice)] = [:]
    private var wantScan = false
    private var userDisconnected = false
    private static let lastDeviceKey = "lastDeviceID"

    var rememberedDevice: UUID? {
        UserDefaults.standard.string(forKey: Self.lastDeviceKey).flatMap(UUID.init(uuidString:))
    }

    func forgetDevice() {
        UserDefaults.standard.removeObject(forKey: Self.lastDeviceKey)
    }

    func startScan() {
        wantScan = true
        userDisconnected = false
        if let central {
            if central.state == .poweredOn { scan() }
        } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    func stopScan() {
        wantScan = false
        central?.stopScan()
    }

    func connect(_ id: UUID) {
        guard let central, let entry = found[id] else { return }
        central.stopScan()
        let p = entry.peripheral
        peripheral = p
        p.delegate = self
        onStatus?(.connecting(entry.device.name))
        central.connect(p, options: nil)
    }

    func disconnect() {
        userDisconnected = true
        wantScan = false
        central?.stopScan()
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil
        rx = nil
        onStatus?(.off)
    }

    func send(_ line: String) {
        guard let p = peripheral, let rx, p.state == .connected else { return }
        var data = Data((line + "\n").utf8)
        let max = max(20, p.maximumWriteValueLength(for: .withResponse))
        while !data.isEmpty {
            let chunk = data.prefix(max)
            // With-response writes trigger iOS pairing (passkey prompt) the first time.
            p.writeValue(Data(chunk), for: rx, type: .withResponse)
            data = Data(data.dropFirst(chunk.count))
        }
    }

    private func scan() {
        guard let central else { return }
        found.removeAll()
        onDevices?([])
        onStatus?(.scanning)
        // A dongle that's already connected to iOS (e.g. by a previous app run) doesn't advertise.
        for p in central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID]) {
            record(p, name: p.name ?? "PocketOBD", rssi: 0)
        }
        central.scanForPeripherals(withServices: [Self.serviceUUID],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    private func record(_ p: CBPeripheral, name: String, rssi: Int) {
        found[p.identifier] = (p, DiscoveredDevice(id: p.identifier, name: name, rssi: rssi))
        onDevices?(found.values.map(\.device).sorted { $0.rssi > $1.rssi })
        if peripheral == nil, p.identifier == rememberedDevice {
            connect(p.identifier)
        }
    }

    private func name(of p: CBPeripheral) -> String { found[p.identifier]?.device.name ?? p.name ?? "PocketOBD" }
}

extension BLETransport: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if wantScan { scan() }
        case .poweredOff:
            onStatus?(.unavailable("Bluetooth is turned off."))
        case .unauthorized:
            onStatus?(.unavailable("Bluetooth permission is off. Turn it on in Settings > PocketOBD."))
        case .unsupported:
            onStatus?(.unavailable("This device doesn't support Bluetooth LE."))
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "PocketOBD"
        record(peripheral, name: name, rssi: RSSI.intValue)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.lastDeviceKey)
        buffer.removeAll()
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        onError?("Couldn't connect: \(error?.localizedDescription ?? "unknown error")")
        self.peripheral = nil
        if wantScan { scan() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        rx = nil
        buffer.removeAll()
        if userDisconnected {
            userDisconnected = false
            onStatus?(.off)
        } else {
            // The dongle went to sleep or the car was switched off. iOS keeps this connection
            // request open and reconnects as soon as the dongle advertises again.
            onStatus?(.connecting(name(of: peripheral)))
            central.connect(peripheral, options: nil)
        }
    }
}

extension BLETransport: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let svc = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            onError?("This device isn't a PocketOBD dongle.")
            return
        }
        peripheral.discoverCharacteristics([Self.rxUUID, Self.txUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for ch in service.characteristics ?? [] {
            if ch.uuid == Self.rxUUID { rx = ch }
            if ch.uuid == Self.txUUID { peripheral.setNotifyValue(true, for: ch) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            onError?("Couldn't subscribe: \(error.localizedDescription)")
            return
        }
        if characteristic.uuid == Self.txUUID, characteristic.isNotifying, rx != nil {
            onStatus?(.connected(name(of: peripheral)))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        buffer.append(value)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<nl]
            buffer = Data(buffer[buffer.index(after: nl)...])
            if let line = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !line.isEmpty {
                onLine?(line)
            }
        }
        if buffer.count > 8192 { buffer.removeAll() }  // garbage guard
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let error else { return }
        let ns = error as NSError
        if ns.domain == CBATTErrorDomain,
           [CBATTError.insufficientAuthentication.rawValue, CBATTError.insufficientEncryption.rawValue].contains(ns.code) {
            onError?("Pairing failed. Check the passkey (set in firmware config.h). If you re-flashed the dongle, forget it in iOS Settings > Bluetooth and try again.")
        } else {
            onError?("Send failed: \(error.localizedDescription)")
        }
    }
}
