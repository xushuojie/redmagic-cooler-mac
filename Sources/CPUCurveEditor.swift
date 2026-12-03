import SwiftUI

struct CPUCurveEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var curve: CPUCurve
    let apply: (CPUCurve) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑 CPU 温度曲线").font(.title2.bold())
            HStack {
                Text("低于所有阈值时")
                Spacer()
                gearPicker($curve.base)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach($curve.rules) { $rule in
                        HStack {
                            Stepper("达到 \(rule.temperature) °C", value: $rule.temperature, in: 1...125)
                                .monospacedDigit()
                            gearPicker($rule.gear)
                            Button { curve.rules.removeAll { $0.id == rule.id } } label: {
                                Image(systemName: "minus.circle")
                            }.accessibilityLabel("删除 \(rule.temperature) 度规则")
                        }
                        if curve.rules.filter({ $0.temperature == rule.temperature }).count > 1 {
                            Text("此温度已有规则").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
            HStack {
                Button("添加规则") {
                    let used = Set(curve.rules.map(\.temperature))
                    let start = min((used.max() ?? 45) + 5, 125)
                    if let value = (Array(start...125) + Array(1..<start)).first(where: { !used.contains($0) }) {
                        curve.rules.append(.init(temperature: value, gear: curve.rules.last?.gear ?? curve.base))
                    }
                }.disabled(curve.rules.count >= 125)
                Button("恢复默认曲线") { curve = .standard }
            }
            Divider()
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存并应用") {
                    if let valid = curve.normalized { apply(valid); dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(curve.normalized == nil)
            }
        }.padding(20).frame(width: 410, height: 390)
    }

    private func gearPicker(_ gear: Binding<Int>) -> some View {
        Picker("档位", selection: gear) {
            ForEach(1...9, id: \.self) { Text("\($0) 档").tag($0) }
        }.labelsHidden().frame(width: 80)
    }
}
