import Foundation

// MARK: - Trouble codes

struct TroubleCode: Identifiable, Hashable {
    enum Kind: String {
        case stored = "Stored"        // mode 03: confirmed, usually turns the check-engine light on
        case pending = "Pending"      // mode 07: seen once, not confirmed yet
        case permanent = "Permanent"  // mode 0A: can't be cleared with a scan tool
    }

    let code: String
    let ecu: String
    let kind: Kind
    var id: String { "\(kind.rawValue)-\(ecu)-\(code)" }
    var description: String { DTCDatabase.describe(code) }
    var system: String { DTCDatabase.system(code) }

    /// Decodes a mode 03 / 07 / 0A response: [0x43, (count), A1, B1, A2, B2, ...].
    static func parse(_ responses: [ECUResponse], kind: Kind) -> [TroubleCode] {
        let sid: UInt8 = kind == .stored ? 0x43 : kind == .pending ? 0x47 : 0x4A
        var out: [TroubleCode] = []
        for r in responses {
            var b = r.bytes
            guard b.first == sid else { continue }
            b.removeFirst()
            // On CAN the first byte is the number of codes, which makes the length odd.
            if b.count % 2 == 1 { b.removeFirst() }
            var i = 0
            while i + 1 < b.count {
                if b[i] != 0 || b[i + 1] != 0 {
                    let code = decode(b[i], b[i + 1])
                    if !out.contains(where: { $0.code == code && $0.ecu == r.ecu }) {
                        out.append(TroubleCode(code: code, ecu: r.ecu, kind: kind))
                    }
                }
                i += 2
            }
        }
        return out
    }

    static func decode(_ a: UInt8, _ b: UInt8) -> String {
        let letter = ["P", "C", "B", "U"][Int(a >> 6)]
        return letter + String(a >> 4 & 0x3) + String(format: "%X%X%X", a & 0xF, b >> 4, b & 0xF)
    }
}

// MARK: - Readiness monitors (PID 01 01)

struct MonitorStatus {
    struct Monitor: Identifiable {
        let name: String
        let complete: Bool
        var id: String { name }
    }

    let milOn: Bool
    let dtcCount: Int
    let diesel: Bool
    let monitors: [Monitor]

    init?(_ d: [UInt8]) {
        guard d.count >= 4 else { return nil }
        milOn = d[0] & 0x80 != 0
        dtcCount = Int(d[0] & 0x7F)
        diesel = d[1] & 0x08 != 0
        var list: [Monitor] = []
        let continuous = ["Misfire", "Fuel system", "Components"]
        for (i, name) in continuous.enumerated() where d[1] & (1 << i) != 0 {
            list.append(Monitor(name: name, complete: d[1] & (1 << (i + 4)) == 0))
        }
        let spark = ["Catalyst", "Heated catalyst", "Evaporative system", "Secondary air system",
                     "A/C refrigerant", "Oxygen sensor", "Oxygen sensor heater", "EGR / VVT system"]
        let compression = ["NMHC catalyst", "NOx / SCR aftertreatment", "", "Boost pressure",
                           "", "Exhaust gas sensor", "Particulate filter", "EGR / VVT system"]
        let names = diesel ? compression : spark
        for i in 0..<8 where d[2] & (1 << i) != 0 && !names[i].isEmpty {
            list.append(Monitor(name: names[i], complete: d[3] & (1 << i) == 0))
        }
        monitors = list
    }

    var incompleteCount: Int { monitors.filter { !$0.complete }.count }
}

// MARK: - Freeze frame (mode 02)

struct FreezeFrame {
    struct Item: Identifiable {
        let pid: UInt8
        let data: [UInt8]
        var id: UInt8 { pid }
    }

    let code: String?
    var items: [Item]

    static let pids: [UInt8] = [0x03, 0x04, 0x05, 0x06, 0x07, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x11, 0x42]
}

// MARK: - Code descriptions

enum DTCDatabase {
    static func describe(_ code: String) -> String {
        if let d = generic[code] { return d }
        if code.count == 5, code.dropFirst().first.map({ "13".contains($0) }) == true {
            return "Manufacturer-specific code. Look it up for your make."
        }
        return system(code)
    }

    static func system(_ code: String) -> String {
        let chars = Array(code)
        guard chars.count == 5 else { return "Unknown" }
        switch chars[0] {
        case "C": return "Chassis (brakes, steering, suspension)"
        case "B": return "Body (airbags, climate, lighting)"
        case "U": return "Network / module communication"
        default: break
        }
        switch chars[2] {
        case "0", "1", "2": return "Fuel and air metering"
        case "3": return "Ignition system or misfire"
        case "4": return "Auxiliary emission controls"
        case "5": return "Speed, idle control and inputs"
        case "6": return "Computer and output circuits"
        case "7", "8", "9": return "Transmission"
        case "A", "B", "C": return "Hybrid / electric propulsion"
        default: return "Powertrain"
        }
    }

    static let generic: [String: String] = {
        var d: [String: String] = [
            "P0010": "Intake camshaft actuator circuit (bank 1)",
            "P0011": "Intake camshaft timing over-advanced (bank 1)",
            "P0012": "Intake camshaft timing over-retarded (bank 1)",
            "P0013": "Exhaust camshaft actuator circuit (bank 1)",
            "P0014": "Exhaust camshaft timing over-advanced (bank 1)",
            "P0015": "Exhaust camshaft timing over-retarded (bank 1)",
            "P0016": "Crankshaft / camshaft position correlation (bank 1, sensor A)",
            "P0017": "Crankshaft / camshaft position correlation (bank 1, sensor B)",
            "P0018": "Crankshaft / camshaft position correlation (bank 2, sensor A)",
            "P0019": "Crankshaft / camshaft position correlation (bank 2, sensor B)",
            "P0020": "Intake camshaft actuator circuit (bank 2)",
            "P0021": "Intake camshaft timing over-advanced (bank 2)",
            "P0022": "Intake camshaft timing over-retarded (bank 2)",
            "P0030": "O2 sensor heater control circuit (bank 1, sensor 1)",
            "P0036": "O2 sensor heater control circuit (bank 1, sensor 2)",
            "P0068": "Manifold pressure / airflow vs. throttle position correlation",
            "P0087": "Fuel rail / system pressure too low",
            "P0088": "Fuel rail / system pressure too high",
            "P0089": "Fuel pressure regulator performance",
            "P0093": "Fuel system large leak detected",
            "P0096": "Intake air temperature sensor 2 range / performance",
            "P0100": "Mass air flow sensor circuit",
            "P0101": "Mass air flow sensor range / performance",
            "P0102": "Mass air flow sensor circuit low",
            "P0103": "Mass air flow sensor circuit high",
            "P0106": "Manifold pressure sensor range / performance",
            "P0107": "Manifold pressure sensor circuit low",
            "P0108": "Manifold pressure sensor circuit high",
            "P0110": "Intake air temperature sensor circuit",
            "P0111": "Intake air temperature sensor range / performance",
            "P0112": "Intake air temperature sensor circuit low",
            "P0113": "Intake air temperature sensor circuit high",
            "P0115": "Engine coolant temperature sensor circuit",
            "P0116": "Engine coolant temperature sensor range / performance",
            "P0117": "Engine coolant temperature sensor circuit low",
            "P0118": "Engine coolant temperature sensor circuit high",
            "P0119": "Engine coolant temperature sensor intermittent",
            "P0120": "Throttle / pedal position sensor A circuit",
            "P0121": "Throttle / pedal position sensor A range / performance",
            "P0122": "Throttle / pedal position sensor A circuit low",
            "P0123": "Throttle / pedal position sensor A circuit high",
            "P0125": "Coolant too cold for closed-loop fuel control",
            "P0128": "Thermostat: coolant below regulating temperature",
            "P0171": "System too lean (bank 1)",
            "P0172": "System too rich (bank 1)",
            "P0174": "System too lean (bank 2)",
            "P0175": "System too rich (bank 2)",
            "P0181": "Fuel temperature sensor A range / performance",
            "P0191": "Fuel rail pressure sensor range / performance",
            "P0192": "Fuel rail pressure sensor circuit low",
            "P0193": "Fuel rail pressure sensor circuit high",
            "P0200": "Injector circuit",
            "P0217": "Engine over-temperature",
            "P0219": "Engine over-speed",
            "P0220": "Throttle / pedal position sensor B circuit",
            "P0221": "Throttle / pedal position sensor B range / performance",
            "P0222": "Throttle / pedal position sensor B circuit low",
            "P0223": "Throttle / pedal position sensor B circuit high",
            "P0234": "Turbo / supercharger overboost",
            "P0236": "Boost pressure sensor A range / performance",
            "P0237": "Boost pressure sensor A circuit low",
            "P0238": "Boost pressure sensor A circuit high",
            "P0299": "Turbo / supercharger underboost",
            "P0300": "Random / multiple cylinder misfire",
            "P0313": "Misfire detected with low fuel",
            "P0316": "Misfire detected on start-up (first 1000 revolutions)",
            "P0320": "Engine speed input circuit",
            "P0325": "Knock sensor 1 circuit (bank 1)",
            "P0326": "Knock sensor 1 range / performance (bank 1)",
            "P0327": "Knock sensor 1 circuit low (bank 1)",
            "P0328": "Knock sensor 1 circuit high (bank 1)",
            "P0332": "Knock sensor 2 circuit low (bank 2)",
            "P0335": "Crankshaft position sensor A circuit",
            "P0336": "Crankshaft position sensor A range / performance",
            "P0340": "Camshaft position sensor A circuit (bank 1)",
            "P0341": "Camshaft position sensor A range / performance (bank 1)",
            "P0345": "Camshaft position sensor A circuit (bank 2)",
            "P0365": "Camshaft position sensor B circuit (bank 1)",
            "P0380": "Glow plug / heater circuit A",
            "P0400": "EGR flow",
            "P0401": "EGR flow insufficient",
            "P0402": "EGR flow excessive",
            "P0403": "EGR control circuit",
            "P0404": "EGR control circuit range / performance",
            "P0405": "EGR sensor A circuit low",
            "P0406": "EGR sensor A circuit high",
            "P0410": "Secondary air injection system",
            "P0411": "Secondary air injection incorrect flow",
            "P0420": "Catalyst efficiency below threshold (bank 1)",
            "P0421": "Warm-up catalyst efficiency below threshold (bank 1)",
            "P0430": "Catalyst efficiency below threshold (bank 2)",
            "P0440": "Evaporative emission (EVAP) system",
            "P0441": "EVAP system incorrect purge flow",
            "P0442": "EVAP system small leak",
            "P0443": "EVAP purge control valve circuit",
            "P0446": "EVAP vent control circuit",
            "P0449": "EVAP vent valve / solenoid circuit",
            "P0451": "EVAP pressure sensor range / performance",
            "P0452": "EVAP pressure sensor low",
            "P0453": "EVAP pressure sensor high",
            "P0455": "EVAP system large leak",
            "P0456": "EVAP system very small leak",
            "P0457": "EVAP leak detected (fuel cap loose or off)",
            "P0460": "Fuel level sensor A circuit",
            "P0461": "Fuel level sensor A range / performance",
            "P0462": "Fuel level sensor A circuit low",
            "P0463": "Fuel level sensor A circuit high",
            "P0480": "Cooling fan 1 control circuit",
            "P0491": "Secondary air injection insufficient flow (bank 1)",
            "P0496": "EVAP high purge flow",
            "P0497": "EVAP low purge flow",
            "P0500": "Vehicle speed sensor A",
            "P0501": "Vehicle speed sensor A range / performance",
            "P0503": "Vehicle speed sensor A intermittent / erratic",
            "P0505": "Idle air control system",
            "P0506": "Idle RPM lower than expected",
            "P0507": "Idle RPM higher than expected",
            "P0520": "Engine oil pressure sensor / switch circuit",
            "P0521": "Engine oil pressure sensor range / performance",
            "P0530": "A/C refrigerant pressure sensor A circuit",
            "P0562": "System voltage low",
            "P0563": "System voltage high",
            "P0571": "Brake switch A circuit",
            "P0600": "Serial communication link",
            "P0601": "Control module memory checksum error",
            "P0602": "Control module programming error",
            "P0603": "Control module keep-alive memory error",
            "P0604": "Control module RAM error",
            "P0606": "Control module processor fault",
            "P0607": "Control module performance",
            "P0611": "Fuel injector control module performance",
            "P0620": "Generator control circuit",
            "P0621": "Generator lamp control circuit",
            "P0622": "Generator field control circuit",
            "P0627": "Fuel pump A control circuit open",
            "P0638": "Throttle actuator range / performance (bank 1)",
            "P0641": "Sensor reference voltage A circuit open",
            "P0645": "A/C clutch relay control circuit",
            "P0700": "Transmission control system (see transmission codes)",
            "P0705": "Transmission range sensor circuit",
            "P0710": "Transmission fluid temperature sensor circuit",
            "P0715": "Input / turbine speed sensor circuit",
            "P0720": "Output speed sensor circuit",
            "P0730": "Incorrect gear ratio",
            "P0740": "Torque converter clutch solenoid circuit",
            "P0741": "Torque converter clutch stuck off",
            "P0750": "Shift solenoid A",
            "P0755": "Shift solenoid B",
            "P0760": "Shift solenoid C",
            "P0765": "Shift solenoid D",
            "P0780": "Shift error",
            "P0841": "Transmission fluid pressure sensor A range / performance",
            "P0900": "Clutch actuator circuit open",
            "P0A80": "Replace hybrid battery pack",
            "P2002": "Diesel particulate filter efficiency below threshold (bank 1)",
            "P2004": "Intake manifold runner stuck open (bank 1)",
            "P2096": "Post-catalyst fuel trim too lean (bank 1)",
            "P2097": "Post-catalyst fuel trim too rich (bank 1)",
            "P20EE": "SCR NOx catalyst efficiency below threshold (bank 1)",
            "P2101": "Throttle actuator motor circuit range / performance",
            "P2135": "Throttle / pedal position sensor A/B correlation",
            "P2138": "Throttle / pedal position sensor D/E correlation",
            "P2187": "System too lean at idle (bank 1)",
            "P2188": "System too rich at idle (bank 1)",
            "P2195": "O2 sensor stuck lean (bank 1, sensor 1)",
            "P2196": "O2 sensor stuck rich (bank 1, sensor 1)",
            "P2270": "O2 sensor stuck lean (bank 1, sensor 2)",
            "P2271": "O2 sensor stuck rich (bank 1, sensor 2)",
            "P2279": "Intake air system leak",
            "P242F": "Diesel particulate filter restriction: ash build-up",
            "P2463": "Diesel particulate filter restriction: soot build-up",
            "U0001": "High-speed CAN communication bus",
            "U0073": "Control module communication bus A off",
            "U0100": "Lost communication with engine control module",
            "U0101": "Lost communication with transmission control module",
            "U0121": "Lost communication with ABS control module",
            "U0140": "Lost communication with body control module",
            "U0155": "Lost communication with instrument cluster",
        ]
        // P0130-P0135, P0136-P0141, P0150-P0155, P0156-P0161 (decimal sequences)
        let o2: [(Int, String)] = [(130, "bank 1, sensor 1"), (136, "bank 1, sensor 2"),
                                   (150, "bank 2, sensor 1"), (156, "bank 2, sensor 2")]
        let o2Faults = ["circuit", "low voltage", "high voltage", "slow response", "no activity", "heater circuit"]
        for (base, where_) in o2 {
            for (k, f) in o2Faults.enumerated() {
                d[String(format: "P0%03d", base + k)] = "O2 sensor \(f) (\(where_))"
            }
        }
        for cyl in 1...12 {
            d[String(format: "P03%02d", cyl)] = "Cylinder \(cyl) misfire detected"
            if cyl <= 9 { d["P020\(cyl)"] = "Injector circuit, cylinder \(cyl)" }
            if cyl <= 9 { d["P035\(cyl)"] = "Ignition coil \(cyl) circuit" }
        }
        return d
    }()
}
