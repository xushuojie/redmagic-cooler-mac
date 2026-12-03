import Foundation

@main
struct CPURegulatorTests {
    static func main() {
        let curve = CPUCurve.standard
        var policy = CPURegulator()
        func sample(_ value: Double?, _ seconds: Int) -> Int? {
            policy.sample(value, at: Double(seconds))
            return policy.target(curve, at: Double(seconds))
        }
        precondition(sample(nil, 0) == nil && policy.needsFallback)
        precondition(sample(74, 2) == nil && policy.needsFallback)
        precondition(sample(95, 4) == nil && policy.needsFallback)
        precondition(sample(74, 6) == 5 && !policy.needsFallback)
        precondition(sample(78, 8) == 7)
        precondition(sample(74, 10) == 7)
        for t in stride(from: 12, through: 28, by: 2) { precondition(sample(74, t) == 7) }
        precondition(sample(74, 30) == 5)
        precondition(sample(nil, 32) == nil && !policy.needsFallback)
        precondition(sample(nil, 40) == nil && policy.needsFallback)
        precondition(sample(94, 42) == nil && policy.needsFallback)
        precondition(sample(nil, 44) == nil && policy.needsFallback)
        precondition(sample(94, 46) == nil && policy.needsFallback)
        precondition(sample(94, 48) == nil && policy.needsFallback)
        precondition(sample(94, 50) == 9 && !policy.needsFallback)

        var custom = CPUCurve(base: 2, rules: [.init(temperature: 78, gear: 8), .init(temperature: 50, gear: 4)])
        precondition(custom.normalized?.rules.first?.gear == 4)
        policy.resetCurve()
        precondition(policy.target(custom.normalized!, at: 50) == 8)
        custom.rules[0].temperature = 50
        precondition(custom.normalized == nil)
        custom.rules = []
        policy.resetCurve()
        precondition(policy.target(custom, at: 50) == 2)
        custom.base = 10
        precondition(custom.normalized == nil)
        precondition((try! JSONDecoder().decode(CPUCurve.self, from: JSONEncoder().encode(curve))) == curve)
        print("CPU 曲线、滤波、降档延时和失温恢复测试通过")
    }
}
