import Foundation

/// Physical quantity of a PID, used for unit conversion and formatting.
enum Quantity {
    case rpm, speed, temperature, percent, pressure, airflow, voltage, seconds, minutes,
         distance, degrees, ratio, fuelRate, torque, count, current
}

enum UnitSystem: String, CaseIterable, Identifiable {
    case metric, us
    var id: String { rawValue }
    var label: String { self == .metric ? "Metric" : "US" }
}

struct Measurement {
    let value: Double
    let unit: String
    let digits: Int

    var text: String { value.formatted(.number.precision(.fractionLength(digits))) }
}

extension Quantity {
    func convert(_ v: Double, to units: UnitSystem) -> Measurement {
        let us = units == .us
        switch self {
        case .rpm: return Measurement(value: v, unit: "rpm", digits: 0)
        case .speed: return us ? Measurement(value: v * 0.621371, unit: "mph", digits: 0) : Measurement(value: v, unit: "km/h", digits: 0)
        case .temperature: return us ? Measurement(value: v * 9 / 5 + 32, unit: "°F", digits: 0) : Measurement(value: v, unit: "°C", digits: 0)
        case .percent: return Measurement(value: v, unit: "%", digits: 1)
        case .pressure: return us ? Measurement(value: v * 0.145038, unit: "psi", digits: 1) : Measurement(value: v, unit: "kPa", digits: 0)
        case .airflow: return us ? Measurement(value: v * 0.132277, unit: "lb/min", digits: 2) : Measurement(value: v, unit: "g/s", digits: 2)
        case .voltage: return Measurement(value: v, unit: "V", digits: 2)
        case .seconds: return Measurement(value: v, unit: "s", digits: 0)
        case .minutes: return Measurement(value: v, unit: "min", digits: 0)
        case .distance: return us ? Measurement(value: v * 0.621371, unit: "mi", digits: 0) : Measurement(value: v, unit: "km", digits: 0)
        case .degrees: return Measurement(value: v, unit: "°", digits: 1)
        case .ratio: return Measurement(value: v, unit: "λ", digits: 3)
        case .fuelRate: return us ? Measurement(value: v * 0.264172, unit: "gal/h", digits: 2) : Measurement(value: v, unit: "L/h", digits: 2)
        case .torque: return us ? Measurement(value: v * 0.737562, unit: "lb·ft", digits: 0) : Measurement(value: v, unit: "N·m", digits: 0)
        case .count: return Measurement(value: v, unit: "", digits: 0)
        case .current: return Measurement(value: v, unit: "mA", digits: 2)
        }
    }
}

/// A mode 01 parameter and how to decode it. Formulas follow SAE J1979.
struct PID: Identifiable {
    let id: UInt8
    let name: String
    let quantity: Quantity
    let range: ClosedRange<Double>
    let decode: ([UInt8]) -> Double?
    var text: (([UInt8]) -> String?)?

    var hex: String { String(format: "%02X", id) }

    func measurement(_ data: [UInt8], units: UnitSystem) -> Measurement? {
        decode(data).map { quantity.convert($0, to: units) }
    }

    func displayRange(units: UnitSystem) -> ClosedRange<Double> {
        let lo = quantity.convert(range.lowerBound, to: units).value
        let hi = quantity.convert(range.upperBound, to: units).value
        return min(lo, hi)...max(lo, hi)
    }
}

// MARK: - Decoders

private func a(_ d: [UInt8]) -> Double? { d.count >= 1 ? Double(d[0]) : nil }
private func ab(_ d: [UInt8]) -> Double? { d.count >= 2 ? Double(Int(d[0]) << 8 | Int(d[1])) : nil }
private func cd(_ d: [UInt8]) -> Double? { d.count >= 4 ? Double(Int(d[2]) << 8 | Int(d[3])) : nil }
private func pct(_ d: [UInt8]) -> Double? { a(d).map { $0 * 100 / 255 } }
private func temp(_ d: [UInt8]) -> Double? { a(d).map { $0 - 40 } }
private func trim(_ d: [UInt8]) -> Double? { a(d).map { ($0 - 128) * 100 / 128 } }
private func catTemp(_ d: [UInt8]) -> Double? { ab(d).map { $0 / 10 - 40 } }
private func o2Volts(_ d: [UInt8]) -> Double? { a(d).map { $0 / 200 } }
private func lambda(_ d: [UInt8]) -> Double? { ab(d).map { $0 * 2 / 65536 } }

private let fuelSystemStatus: [UInt8: String] = [
    0x01: "Open loop (engine cold)", 0x02: "Closed loop", 0x04: "Open loop (load / decel)",
    0x08: "Open loop (system fault)", 0x10: "Closed loop (feedback fault)",
]

private let obdStandards: [UInt8: String] = [
    1: "OBD-II (CARB)", 2: "OBD (EPA)", 3: "OBD and OBD-II", 4: "OBD-I", 5: "Not OBD compliant",
    6: "EOBD (Europe)", 7: "EOBD and OBD-II", 8: "EOBD and OBD", 9: "EOBD, OBD and OBD-II",
    10: "JOBD (Japan)", 11: "JOBD and OBD-II", 12: "JOBD and EOBD", 13: "JOBD, EOBD and OBD-II",
    17: "EMD", 18: "EMD+", 19: "HD OBD-C", 20: "HD OBD", 21: "WWH OBD", 23: "HD EOBD-I",
    24: "HD EOBD-I N", 25: "HD EOBD-II", 26: "HD EOBD-II N", 28: "OBDBr-1", 29: "OBDBr-2",
    30: "KOBD (Korea)", 31: "IOBD I", 32: "IOBD II", 33: "HD EOBD-IV",
]

private let fuelTypes: [UInt8: String] = [
    1: "Gasoline", 2: "Methanol", 3: "Ethanol", 4: "Diesel", 5: "LPG", 6: "CNG", 7: "Propane",
    8: "Electric", 9: "Bifuel (gasoline)", 10: "Bifuel (methanol)", 11: "Bifuel (ethanol)",
    12: "Bifuel (LPG)", 13: "Bifuel (CNG)", 14: "Bifuel (propane)", 15: "Bifuel (electric)",
    16: "Bifuel (electric/combustion)", 17: "Hybrid gasoline", 18: "Hybrid ethanol", 19: "Hybrid diesel",
    20: "Hybrid electric", 21: "Hybrid (electric/combustion)", 22: "Hybrid regenerative", 23: "Bifuel (diesel)",
]

enum PIDTable {
    static let all: [PID] = {
        var list: [PID] = [
            PID(id: 0x03, name: "Fuel system status", quantity: .count, range: 0...255, decode: { _ in nil },
                text: { d in d.first.flatMap { fuelSystemStatus[$0] } }),
            PID(id: 0x04, name: "Engine load", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x05, name: "Coolant temperature", quantity: .temperature, range: -40...130, decode: temp),
            PID(id: 0x06, name: "Short-term fuel trim (bank 1)", quantity: .percent, range: -25...25, decode: trim),
            PID(id: 0x07, name: "Long-term fuel trim (bank 1)", quantity: .percent, range: -25...25, decode: trim),
            PID(id: 0x08, name: "Short-term fuel trim (bank 2)", quantity: .percent, range: -25...25, decode: trim),
            PID(id: 0x09, name: "Long-term fuel trim (bank 2)", quantity: .percent, range: -25...25, decode: trim),
            PID(id: 0x0A, name: "Fuel pressure", quantity: .pressure, range: 0...765, decode: { a($0).map { $0 * 3 } }),
            PID(id: 0x0B, name: "Intake manifold pressure", quantity: .pressure, range: 0...255, decode: a),
            PID(id: 0x0C, name: "Engine speed", quantity: .rpm, range: 0...8000, decode: { ab($0).map { $0 / 4 } }),
            PID(id: 0x0D, name: "Vehicle speed", quantity: .speed, range: 0...240, decode: a),
            PID(id: 0x0E, name: "Timing advance", quantity: .degrees, range: -64...64, decode: { a($0).map { $0 / 2 - 64 } }),
            PID(id: 0x0F, name: "Intake air temperature", quantity: .temperature, range: -40...100, decode: temp),
            PID(id: 0x10, name: "Mass air flow", quantity: .airflow, range: 0...250, decode: { ab($0).map { $0 / 100 } }),
            PID(id: 0x11, name: "Throttle position", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x1C, name: "OBD standard", quantity: .count, range: 0...255, decode: { _ in nil },
                text: { d in d.first.map { obdStandards[$0] ?? "Type \($0)" } }),
            PID(id: 0x1F, name: "Run time since start", quantity: .seconds, range: 0...65535, decode: ab),
            PID(id: 0x21, name: "Distance with MIL on", quantity: .distance, range: 0...65535, decode: ab),
            PID(id: 0x22, name: "Fuel rail pressure (vs. manifold)", quantity: .pressure, range: 0...5177, decode: { ab($0).map { $0 * 0.079 } }),
            PID(id: 0x23, name: "Fuel rail pressure", quantity: .pressure, range: 0...655350, decode: { ab($0).map { $0 * 10 } }),
            PID(id: 0x2C, name: "Commanded EGR", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x2D, name: "EGR error", quantity: .percent, range: -100...100, decode: trim),
            PID(id: 0x2E, name: "Commanded evaporative purge", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x2F, name: "Fuel level", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x30, name: "Warm-ups since codes cleared", quantity: .count, range: 0...255, decode: a),
            PID(id: 0x31, name: "Distance since codes cleared", quantity: .distance, range: 0...65535, decode: ab),
            PID(id: 0x32, name: "Evap system vapor pressure", quantity: .pressure, range: -8.2...8.2,
                decode: { d in d.count >= 2 ? Double(Int16(bitPattern: UInt16(d[0]) << 8 | UInt16(d[1]))) / 4000 : nil }),
            PID(id: 0x33, name: "Barometric pressure", quantity: .pressure, range: 0...255, decode: a),
            PID(id: 0x3C, name: "Catalyst temp (bank 1, sensor 1)", quantity: .temperature, range: -40...1000, decode: catTemp),
            PID(id: 0x3D, name: "Catalyst temp (bank 2, sensor 1)", quantity: .temperature, range: -40...1000, decode: catTemp),
            PID(id: 0x3E, name: "Catalyst temp (bank 1, sensor 2)", quantity: .temperature, range: -40...1000, decode: catTemp),
            PID(id: 0x3F, name: "Catalyst temp (bank 2, sensor 2)", quantity: .temperature, range: -40...1000, decode: catTemp),
            PID(id: 0x42, name: "Control module voltage", quantity: .voltage, range: 0...18, decode: { ab($0).map { $0 / 1000 } }),
            PID(id: 0x43, name: "Absolute load", quantity: .percent, range: 0...200, decode: { ab($0).map { $0 * 100 / 255 } }),
            PID(id: 0x44, name: "Commanded air-fuel ratio", quantity: .ratio, range: 0...2, decode: lambda),
            PID(id: 0x45, name: "Relative throttle position", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x46, name: "Ambient air temperature", quantity: .temperature, range: -40...60, decode: temp),
            PID(id: 0x47, name: "Absolute throttle position B", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x49, name: "Accelerator pedal position D", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x4A, name: "Accelerator pedal position E", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x4C, name: "Commanded throttle actuator", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x4D, name: "Time run with MIL on", quantity: .minutes, range: 0...65535, decode: ab),
            PID(id: 0x4E, name: "Time since codes cleared", quantity: .minutes, range: 0...65535, decode: ab),
            PID(id: 0x51, name: "Fuel type", quantity: .count, range: 0...255, decode: { _ in nil },
                text: { d in d.first.map { fuelTypes[$0] ?? "Type \($0)" } }),
            PID(id: 0x52, name: "Ethanol fuel", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x5A, name: "Relative accelerator pedal", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x5B, name: "Hybrid battery remaining", quantity: .percent, range: 0...100, decode: pct),
            PID(id: 0x5C, name: "Engine oil temperature", quantity: .temperature, range: -40...160, decode: temp),
            PID(id: 0x5D, name: "Fuel injection timing", quantity: .degrees, range: -210...302, decode: { ab($0).map { $0 / 128 - 210 } }),
            PID(id: 0x5E, name: "Engine fuel rate", quantity: .fuelRate, range: 0...60, decode: { ab($0).map { $0 / 20 } }),
            PID(id: 0x61, name: "Driver demand torque", quantity: .percent, range: -125...130, decode: { a($0).map { $0 - 125 } }),
            PID(id: 0x62, name: "Actual engine torque", quantity: .percent, range: -125...130, decode: { a($0).map { $0 - 125 } }),
            PID(id: 0x63, name: "Engine reference torque", quantity: .torque, range: 0...1000, decode: ab),
            PID(id: 0xA6, name: "Odometer", quantity: .distance, range: 0...999999,
                decode: { d in d.count >= 4 ? Double(UInt32(d[0]) << 24 | UInt32(d[1]) << 16 | UInt32(d[2]) << 8 | UInt32(d[3])) / 10 : nil }),
        ]
        // Narrow-band O2 sensors 1-8 (voltage)
        for i in 0..<8 {
            list.append(PID(id: UInt8(0x14 + i), name: "O2 sensor \(i + 1) voltage", quantity: .voltage, range: 0...1.275, decode: o2Volts))
        }
        // Wide-band O2 sensors 1-8 (equivalence ratio)
        for i in 0..<8 {
            list.append(PID(id: UInt8(0x24 + i), name: "O2 sensor \(i + 1) λ (wide band)", quantity: .ratio, range: 0...2, decode: lambda))
            list.append(PID(id: UInt8(0x34 + i), name: "O2 sensor \(i + 1) current", quantity: .current, range: -128...128,
                            decode: { cd($0).map { $0 / 256 - 128 } }))
        }
        return list.sorted { $0.id < $1.id }
    }()

    static let byID: [UInt8: PID] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// PIDs polled continuously for the dashboard (when the car supports them).
    static let dashboard: [UInt8] = [0x0C, 0x0D, 0x05, 0x04, 0x11, 0x42, 0x0F, 0x2F, 0x10, 0x5E, 0x0E, 0x0B, 0x5C, 0x46]

    /// Status-type PIDs that don't make sense as live numbers.
    static let oneShot: Set<UInt8> = [0x03, 0x1C, 0x21, 0x30, 0x31, 0x4D, 0x4E, 0x51, 0x63, 0xA6]
}
