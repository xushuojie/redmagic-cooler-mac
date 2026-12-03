import Foundation

struct CPUCurve: Codable, Equatable {
    struct Rule: Codable, Equatable, Identifiable {
        var id = UUID()
        var temperature: Int
        var gear: Int
    }

    var base = 1
    var rules: [Rule]
    static let standard = CPUCurve(rules: [
        Rule(temperature: 50, gear: 3), Rule(temperature: 65, gear: 5),
        Rule(temperature: 78, gear: 7), Rule(temperature: 88, gear: 9)
    ])

    var normalized: CPUCurve? {
        guard (1...9).contains(base),
              Set(rules.map(\.temperature)).count == rules.count,
              Set(rules.map(\.id)).count == rules.count,
              rules.allSatisfy({ (1...125).contains($0.temperature) && (1...9).contains($0.gear) })
        else { return nil }
        return CPUCurve(base: base, rules: rules.sorted { $0.temperature < $1.temperature })
    }

    private static let key = "macCPUTemperatureCurve"
    static func load() -> CPUCurve {
        guard let data = UserDefaults.standard.data(forKey: key),
              let curve = try? JSONDecoder().decode(Self.self, from: data) else { return .standard }
        return curve.normalized ?? .standard
    }

    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
}

struct CPURegulator {
    private var samples: [Double] = []
    private var lastValid: TimeInterval?
    private(set) var temperature: Double?
    private var band: Int?
    private var belowSince: TimeInterval?
    private(set) var needsFallback = false

    mutating func sample(_ value: Double?, at now: TimeInterval) {
        if let lastValid, now - lastValid >= 10 {
            self = CPURegulator()
            needsFallback = true
        }
        guard let value, value.isFinite, value > 0, value <= 125 else {
            samples.removeAll()
            temperature = nil
            belowSince = nil
            if lastValid == nil { needsFallback = true }
            return
        }
        lastValid = now
        samples.append(value)
        samples = Array(samples.suffix(3))
        temperature = samples.count == 3 ? samples.sorted()[1] : nil
        if temperature != nil { needsFallback = false }
    }

    mutating func resetCurve() { band = nil; belowSince = nil }

    mutating func target(_ curve: CPUCurve, at now: TimeInterval) -> Int? {
        guard let temperature else { return nil }
        let candidate = curve.rules.prefix { Double($0.temperature) <= temperature }.count
        if let band, candidate < band {
            if temperature < Double(curve.rules[band - 1].temperature - 3) {
                if belowSince == nil { belowSince = now }
                if now - (belowSince ?? now) >= 20 { self.band = candidate; belowSince = nil }
            } else { belowSince = nil }
        } else { band = candidate; belowSince = nil }
        guard let band, band > 0 else { return curve.base }
        return curve.rules[band - 1].gear
    }
}
