import AppKit
import Combine
import OSLog
import SwiftUI

@main
struct CoolerApp: App {
    @NSApplicationDelegateAdaptor(CoolerAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("红魔散热器控制", id: "cooler") {
            CoolerDashboard(bluetooth: appDelegate.bluetooth)
                .preferredColorScheme(.dark)
                .frame(minWidth: 850, minHeight: 530)
                .onAppear {
                    let open = openWindow
                    appDelegate.showPanel = { open(id: "cooler") }
                }
        }
        .defaultSize(width: 960, height: 540)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于红魔散热器控制") { appDelegate.showAbout() }
            }
        }
    }
}

private final class CoolerAppDelegate: NSObject, NSApplicationDelegate {
    let bluetooth = CoolerBluetooth()
    var showPanel: (() -> Void)?
    private var statusItem: NSStatusItem?
    private var temperatureUpdates: AnyCancellable?
    private let log = Logger(subsystem: "local.cooler8pro.controller", category: "menu-bar")
    private let maintainerProfile = URL(string: "https://github.com/xushuojie")!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        item.button?.image = NSImage(systemSymbolName: "thermometer.medium", accessibilityDescription: nil)
        item.button?.imagePosition = .imageLeading

        let menu = NSMenu()
        let open = menu.addItem(withTitle: "打开控制面板", action: #selector(openPanel), keyEquivalent: "")
        open.target = self
        menu.addItem(.separator())
        let about = menu.addItem(withTitle: "关于红魔散热器控制", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        let profile = menu.addItem(withTitle: "GitHub · xushuojie", action: #selector(openProfile), keyEquivalent: "")
        profile.target = self
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        item.menu = menu

        temperatureUpdates = bluetooth.telemetry.map(\.temperature).removeDuplicates().sink { [weak self] value in
            self?.updateTemperature(value)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        bluetooth.reconnectAtLaunch()
    }

    @objc private func willSleep() { bluetooth.sleepCPU() }
    @objc private func didWake() { bluetooth.wakeCPU() }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        bluetooth.handOffForQuit { sender.reply(toApplicationShouldTerminate: true) } ? .terminateLater : .terminateNow
    }

    private func updateTemperature(_ temperature: Int?) {
        guard let button = statusItem?.button else { return }
        let display = temperature.map(String.init) ?? "—"
        button.title = "\(display) °C"
        button.setAccessibilityLabel("红魔散热器冷端温度 \(button.title)")
        log.info("Status item title: \(button.title, privacy: .public)")
    }

    @objc private func openPanel() {
        showPanel?()
        NSApp.activate()
    }

    @objc func showAbout() {
        let credits = NSMutableAttributedString(string: "维护者  ")
        credits.append(NSAttributedString(string: "xushuojie", attributes: [.link: maintainerProfile]))
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    @objc private func openProfile() {
        NSWorkspace.shared.open(maintainerProfile)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

private let windowColor = Color(red: 0.052, green: 0.060, blue: 0.072)
private let panelColor = Color(red: 0.081, green: 0.091, blue: 0.108)
private let lineColor = Color.white.opacity(0.09)
private let secondaryText = Color(white: 0.64)
private let accent = Color(red: 1, green: 0.40, blue: 0.30)
private let online = Color(red: 0.53, green: 0.86, blue: 0.69)

private struct CoolerDashboard: View {
    @ObservedObject var bluetooth: CoolerBluetooth
    @State private var chosenColor = RGB.initialSelection
    @State private var confirmBoost = false

    @State private var editingCurve = false

    private var state: CoolerSnapshot { bluetooth.snapshot }
    private var ready: Bool { bluetooth.phase == .ready }

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 20) {
                devicePanel
                    .frame(width: 248)
                VStack(spacing: 14) {
                    TelemetryRow(source: bluetooth.telemetry)
                    coolingControls
                    lightingControls
                    if let message = bluetooth.message, ready {
                        Label(message, systemImage: "exclamationmark.circle")
                            .font(.callout)
                            .foregroundStyle(accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(22)
        }
        .background(windowColor)
        .sheet(isPresented: $editingCurve) {
            CPUCurveEditor(curve: bluetooth.curve, apply: bluetooth.saveCurve)
        }
        .onChange(of: state.color) { _, value in
            if let value { chosenColor = value }
        }
        .confirmationDialog("开启破坏神模式？", isPresented: $confirmBoost, titleVisibility: .visible) {
            Button("开启破坏神模式") { bluetooth.setMode(.boost) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此模式提高制冷功率，并关闭自动温控。")
        }
    }

    private var devicePanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(ready ? online : accent.opacity(0.8))
                    .frame(width: 6, height: 6)
                Text(bluetooth.phase.label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ready ? online : secondaryText)
            }
            .padding(.bottom, 22)
            Text("红魔散热器")
                .font(.system(size: 22, weight: .semibold))
            Text("8 Pro")
                .font(.system(size: 52, weight: .semibold, design: .default))
                .tracking(-3)
                .padding(.top, -4)
            CoolerDrawing(active: state.telemetry.fanRunning, color: state.color?.swiftUIColor ?? accent)
                .frame(maxWidth: .infinity)
                .frame(height: 225)
                .accessibilityHidden(true)
            Divider().overlay(lineColor)
            connectionControls
                .padding(.top, 17)
        }
        .padding(20)
        .background {
            RoundedRectangle(cornerRadius: 19)
                .fill(LinearGradient(colors: [Color(red: 0.12, green: 0.128, blue: 0.149), panelColor, panelColor],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    RoundedRectangle(cornerRadius: 19).strokeBorder(lineColor)
                }
        }
    }

    private var connectionControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch bluetooth.phase {
            case .ready:
                Label(CoolerProtocol.name, systemImage: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(secondaryText)
                Button("断开连接") { bluetooth.disconnect() }
                    .buttonStyle(ControlButton(fullWidth: true))
            case .connecting, .loading, .disconnecting:
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small)
                    Text(bluetooth.phase.label).font(.callout)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if bluetooth.phase != .disconnecting {
                    Button("取消连接") { bluetooth.disconnect() }
                        .buttonStyle(ControlButton(fullWidth: true))
                }
            case .idle, .scanning:
                if bluetooth.devices.isEmpty, let message = bluetooth.adapterMessage ?? bluetooth.message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else if bluetooth.devices.isEmpty {
                    Text(bluetooth.phase == .scanning ? "正在查找附近的散热器…" : "给散热器通电后，搜索并连接。")
                        .font(.callout)
                        .foregroundStyle(secondaryText)
                }
                ForEach(bluetooth.devices.sorted(by: { $0.rssi > $1.rssi })) { device in
                    Button {
                        bluetooth.connect(device)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("连接 8 Pro")
                                if bluetooth.devices.count > 1 {
                                    Text("\(device.rssi) dBm · \(device.id.uuidString.suffix(4))")
                                        .font(.caption.monospacedDigit())
                                }
                            }
                            Spacer()
                            Image(systemName: "arrow.right")
                        }
                    }
                    .buttonStyle(ControlButton(prominent: true, fullWidth: true))
                }
                if bluetooth.phase == .scanning {
                    Button("停止搜索") { bluetooth.stopScan() }
                        .buttonStyle(ControlButton(fullWidth: true))
                } else {
                    Button {
                        bluetooth.scan()
                    } label: {
                        Label(bluetooth.devices.isEmpty ? "搜索散热器" : "重新搜索", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(ControlButton(prominent: bluetooth.devices.isEmpty, fullWidth: true))
                    .disabled(bluetooth.adapterMessage != nil)
                }
            }
        }
    }

    private var coolingControls: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("散热控制")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                if bluetooth.isApplying { ProgressView().controlSize(.small) }
                HStack(spacing: 4) {
                    Button("开启") { bluetooth.setCooling(true) }
                        .buttonStyle(ControlButton(selected: state.cooling == true, compact: true))
                        .disabled(!bluetooth.canWrite(.power) || state.cooling == true)
                    Button("关闭") { bluetooth.setCooling(false) }
                        .buttonStyle(ControlButton(selected: state.cooling == false, compact: true))
                        .disabled(!bluetooth.canWrite(.power) || state.cooling == false)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("散热开关")
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    fieldLabel("运行模式")
                    Spacer()
                    Button("编辑 CPU 温度曲线") { editingCurve = true }
                        .font(.caption)
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 7) {
                    ForEach(CoolingMode.allCases, id: \.self) { mode in
                        Button {
                            if mode == .boost {
                                confirmBoost = true
                            } else {
                                bluetooth.setMode(mode)
                            }
                        } label: {
                            Label(mode.rawValue, systemImage: mode.icon)
                                .lineLimit(1)
                        }
                        .buttonStyle(ControlButton(selected: bluetooth.selectedMode == mode, fullWidth: true))
                        .disabled(!bluetooth.canSelect(mode) || bluetooth.selectedMode == mode)
                    }
                }
            }
            if bluetooth.cpuSelected {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("Mac CPU  " + (bluetooth.cpuTemperature.map { String(format: "%.1f °C", $0) } ?? "— °C"))
                            .monospacedDigit()

                    }
                    Text(bluetooth.cpuStatus).foregroundStyle(secondaryText)
                    HStack {
                        Text("实际档位  " + (state.fanLevel.map(String.init) ?? "—"))
                        if let target = bluetooth.cpuTarget { Text("目标  \(target) 档") }
                        if let limit = state.fanLimit, limit < 9 { Text("供电最高 \(limit) 档") }
                    }.font(.caption)
                }
            } else {
                manualControls
            }
        }
        .padding(17)
        .background(Panel())
    }

    private var manualControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                fieldLabel("手动档位")
                Spacer()
                if let limit = state.fanLimit, state.boostLimited {
                    Text("供电限制 · 最高 \(limit) 档")
                        .font(.caption)
                        .foregroundStyle(accent)
                } else if state.mode == .automatic || state.mode == .boost {
                    Text("切到手动调档后可调整")
                        .font(.caption)
                        .foregroundStyle(secondaryText)
                }
            }
            HStack(spacing: 6) {
                ForEach(1...CoolerProtocol.fanGears.count, id: \.self) { level in
                    let manual = state.mode != .automatic && state.mode != .boost
                    Button {
                        bluetooth.setFan(level)
                    } label: {
                        Text("\(level)")
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    }
                    .accessibilityLabel("\(level) 档")
                    .buttonStyle(ControlButton(selected: manual && state.fanLevel == level,
                                               fullWidth: true))
                    .disabled(!bluetooth.canWrite(.fan) || !manual || level > (state.fanLimit ?? 9))
                }
            }
        }
    }

    private var lightingControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("RGB 灯效")
                .font(.system(size: 17, weight: .semibold))
            HStack(spacing: 6) {
                ForEach(LightingMode.allCases, id: \.self) { mode in
                    Button(mode.title) { bluetooth.setLighting(mode, color: chosenColor) }
                        .buttonStyle(ControlButton(selected: state.lighting == mode, fullWidth: true))
                        .disabled(!bluetooth.canWrite(.lighting))
                }
            }
            HStack(spacing: 8) {
                ColorPicker("自定义颜色", selection: Binding(
                    get: { chosenColor.swiftUIColor },
                    set: { chosenColor = RGB(color: $0) ?? chosenColor }
                ), supportsOpacity: false)
                .fixedSize()
                .font(.callout)
                Spacer()
                Button("应用颜色") {
                    if let mode = state.lighting, mode.usesColor {
                        bluetooth.setLighting(mode, color: chosenColor)
                    }
                }
                .buttonStyle(ControlButton(compact: true))
                .disabled(state.lighting?.usesColor != true || state.color == chosenColor)
            }
            .disabled(!bluetooth.canWrite(.lighting))
        }
        .padding(17)
        .background(Panel())
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(secondaryText)
    }
}

private struct ControlButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var selected = false
    var prominent = false
    var fullWidth = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(prominent ? windowColor : selected ? accent : Color.white.opacity(enabled ? 0.87 : 0.47))
            .padding(.horizontal, compact ? 9 : 8)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: compact ? 28 : 35)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(prominent ? accent : selected ? accent.opacity(0.13) : .white.opacity(0.035))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? accent.opacity(0.6) : lineColor)
                    }
            }
            .opacity(configuration.isPressed ? 0.70 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct Panel: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16)
            .fill(panelColor)
            .overlay {
                RoundedRectangle(cornerRadius: 16).strokeBorder(lineColor)
            }
    }
}

private struct TelemetryRow: View {
    let source: CurrentValueSubject<CoolerTelemetry, Never>
    @State private var state = CoolerTelemetry()

    var body: some View {
        HStack(spacing: 12) {
            Metric(title: "冷端温度", value: state.temperature, unit: "°C", icon: "thermometer.medium", color: accent)
            Metric(title: "风扇转速", value: state.rpm, unit: "RPM", icon: "fan", color: Color(red: 0.58, green: 0.78, blue: 0.96))
            Metric(title: "设备功率", value: state.watts, unit: "W", icon: "bolt", color: Color(red: 0.94, green: 0.76, blue: 0.48))
        }
        .onReceive(source) { state = $0 }
    }
}

private struct Metric: View {
    let title: String
    let value: Int?
    let unit: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(secondaryText)
                .symbolRenderingMode(.monochrome)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value.map(String.init) ?? "—")
                    .font(.system(size: 32, weight: .medium, design: .monospaced))
                    .tracking(-1.5)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .foregroundStyle(value == nil ? secondaryText : color)
                Text(unit)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(secondaryText)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Panel())
        .accessibilityElement(children: .combine)
    }
}

private extension RGB {
    init?(color: Color) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        func byte(_ component: CGFloat) -> UInt8 {
            UInt8((min(1, max(0, component)) * 255).rounded())
        }
        self.init(red: byte(rgb.redComponent), green: byte(rgb.greenComponent), blue: byte(rgb.blueComponent))
    }

    var swiftUIColor: Color {
        Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
    }
}
