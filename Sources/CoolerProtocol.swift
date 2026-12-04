import Foundation

enum CoolerChannel: String, CaseIterable {
    case power = "1011"
    case fan = "1012"
    case lighting = "1013"
    case temperature = "1014"
    case status = "1015"
    case boost = "1017"
    case automatic = "1018"
    case legacyRPM = "1019"
    case legacyWatts = "101A"
    case rpm = "101C"
    case watts = "101D"

    var setting: Bool {
        self == .power || self == .fan || self == .lighting || self == .boost || self == .automatic
    }

    var title: String {
        switch self {
        case .power: "散热开关"
        case .fan: "散热档位"
        case .lighting: "RGB 灯效"
        case .boost: "破坏神模式"
        case .automatic: "自动温控"
        default: "设备数据"
        }
    }
}

enum CoolingMode: String, CaseIterable {
    case manual = "手动调档"
    case automatic = "自动温控"
    case cpu = "Mac CPU 温控"
    case boost = "破坏神模式"

    var icon: String {
        switch self {
        case .cpu: "cpu"
        case .manual: "slider.horizontal.3"
        case .automatic: "thermometer.medium"
        case .boost: "bolt.fill"
        }
    }
}

struct RGB: Equatable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8

    static let initialSelection = RGB(red: 255, green: 88, blue: 62)
}

enum LightingMode: UInt8, CaseIterable {
    case rainbow = 1
    case breathing
    case singleBreath
    case solid
    case temperature
    case off

    var title: String {
        switch self {
        case .rainbow: "炫彩"
        case .breathing: "多彩呼吸"
        case .singleBreath: "单色呼吸"
        case .solid: "常亮"
        case .temperature: "温控"
        case .off: "关闭"
        }
    }

    var usesColor: Bool { self == .singleBreath || self == .solid }

    func payload(color: RGB) -> Data {
        usesColor ? Data([rawValue, color.red, color.green, color.blue]) : Data([rawValue, 0, 0, 0])
    }
}

enum CoolerProtocol {
    static let name = "RM Magcooler 8pro"
    static let advertisedService = "4A41"
    static let manufacturerPrefix: [UInt8] = [0xCA, 0x08, 0x05, 0x08]
    static let service = "D52082AD-E805-9F97-9D4E-1C682D9C9CE6"
    static let fanGears: [UInt8] = [40, 46, 52, 58, 64, 68, 72, 76, 80]
    private static let fanUpperBounds: [UInt8] = [43, 49, 55, 61, 67, 71, 74, 78]

    static func shortUUID(_ uuid: String) -> String {
        let upper = uuid.uppercased()
        guard upper.count == 36, upper.hasPrefix("0000"),
              upper.hasSuffix("-0000-1000-8000-00805F9B34FB") else { return upper }
        return String(upper.dropFirst(4).prefix(4))
    }

    static func matchesAdvertisement(name: String?, manufacturer: Data?, services: Set<String>) -> Bool {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasModelPrefix = manufacturer?.starts(with: manufacturerPrefix) == true
        if let name, !name.isEmpty {
            guard name.caseInsensitiveCompare(Self.name) == .orderedSame else { return false }
            // CoreBluetooth may omit fields from the full advertisement.
            return manufacturer == nil || hasModelPrefix
        }
        return hasModelPrefix && services.contains(advertisedService)
    }

    static func fanLevel(for raw: UInt8) -> Int? {
        guard raw >= fanGears[0] else { return nil }
        return (fanUpperBounds.firstIndex(where: { raw < $0 }) ?? fanUpperBounds.count) + 1
    }
}

struct CoolerTelemetry: Equatable {
    var temperature: Int?
    var rpm: Int?
    var watts: Int?
    var fanRunning: Bool { (rpm ?? 0) > 0 }
}

struct CoolerSnapshot: Equatable {
    var cooling: Bool?
    var fanLevel: Int?
    var fanLimit: Int?
    var lighting: LightingMode?
    var color: RGB?
    var telemetry = CoolerTelemetry()
    var boost: Bool?
    var automatic: Bool?

    var mode: CoolingMode? {
        if boost == true { return .boost }
        if automatic == true { return .automatic }
        return boost == false && automatic == false ? .manual : nil
    }

    var boostLimited: Bool {
        fanLimit.map { $0 < CoolerProtocol.fanGears.count } ?? false
    }

    @discardableResult
    mutating func apply(_ data: Data, from channel: CoolerChannel) -> Bool {
        guard let first = data.first else { return false }
        switch channel {
        case .power:
            switch first {
            case 2: cooling = true
            case 3: cooling = false
            default: return false
            }
        case .fan:
            guard let level = CoolerProtocol.fanLevel(for: first) else { return false }
            fanLevel = level
        case .lighting:
            let mode = LightingMode(rawValue: first)
            if mode?.usesColor == true, data.count >= 4 {
                color = RGB(red: data[1], green: data[2], blue: data[3])
            } else if lighting != mode || mode?.usesColor != true {
                color = nil
            }
            lighting = mode
        case .temperature:
            let raw = first == 4 && data.count == 2 ? data[1] : first
            telemetry.temperature = Int(Int8(bitPattern: raw)) - 6
        case .status:
            return applyStatus(data)
        case .rpm, .legacyRPM:
            guard data.count >= 2 else { return false }
            telemetry.rpm = Int(first) << 8 | Int(data[1])
        case .watts, .legacyWatts:
            guard first <= 50 else { return false }
            telemetry.watts = Int(first)
        case .boost, .automatic:
            guard first <= 1 else { return false }
            if channel == .boost {
                boost = first == 1
            } else {
                automatic = first == 1
            }
        }
        return true
    }

    private mutating func applyStatus(_ data: Data) -> Bool {
        guard data.count >= 2 else { return false }
        switch data[0] {
        case 1, 2, 3:
            let channel: CoolerChannel = data[0] == 1 ? .power : data[0] == 2 ? .fan : .lighting
            return apply(Data(data.dropFirst()), from: channel)
        case 4:
            telemetry.temperature = Int(Int8(bitPattern: data[1])) - 6
        case 7:
            guard Int(data[1]) < CoolerProtocol.fanGears.count else { return false }
            fanLimit = Int(data[1]) + 1
        case 8:
            guard data.count >= 3 else { return false }
            telemetry.rpm = Int(data[1]) << 8 | Int(data[2])
        case 9:
            guard data[1] <= 50 else { return false }
            telemetry.watts = Int(data[1])
        default:
            return false
        }
        return true
    }
}
