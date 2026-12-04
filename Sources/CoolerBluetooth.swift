import Combine
import CoreBluetooth
import Foundation
import OSLog

// A pending read retains its session until the background I/O returns.
private final class CPUTemperatureSession {
    private let reader = coolerTemperatureReaderCreate()
    func read() -> Double { coolerCPUTemperature(reader) }
    deinit { coolerTemperatureReaderDestroy(reader) }
}

final class CoolerBluetooth: NSObject, ObservableObject {
    enum Phase {
        case idle, scanning, connecting, loading, ready, disconnecting

        var label: String {
            switch self {
            case .idle: "未连接"
            case .scanning: "正在搜索"
            case .connecting: "正在连接"
            case .loading: "正在读取设备"
            case .ready: "蓝牙已连接"
            case .disconnecting: "正在断开"
            }
        }
    }

    struct Device: Identifiable {
        let peripheral: CBPeripheral
        let rssi: Int
        var id: UUID { peripheral.identifier }
    }

    private enum Operation: Equatable {
        case read(CoolerChannel)
        case subscribe(CoolerChannel)
        case write(CoolerChannel, Data)

        var channel: CoolerChannel {
            switch self {
            case let .read(channel), let .subscribe(channel), let .write(channel, _): channel
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var adapter: CBManagerState = .unknown
    @Published private(set) var devices: [Device] = []
    let telemetry = CurrentValueSubject<CoolerTelemetry, Never>(CoolerTelemetry())
    private(set) var snapshot = CoolerSnapshot() {
        willSet {
            // The controls only use telemetry to distinguish a spinning fan from a stopped one.
            var previousControls = snapshot
            previousControls.telemetry = newValue.telemetry
            if previousControls != newValue || snapshot.telemetry.fanRunning != newValue.telemetry.fanRunning {
                objectWillChange.send()
            }
        }
        didSet {
            if oldValue.telemetry != snapshot.telemetry { telemetry.send(snapshot.telemetry) }
        }
    }
    @Published private(set) var message: String?
    @Published private(set) var isApplying = false

    @Published private(set) var cpuSelected = false
    @Published private(set) var curve = CPUCurve.load()
    @Published private(set) var cpuTemperature: Double?
    @Published private(set) var cpuTarget: Int?
    @Published private(set) var cpuStatus = ""
    var selectedMode: CoolingMode? { cpuSelected ? .cpu : snapshot.mode }

    private var regulator = CPURegulator()
    private var temperatureSession: CPUTemperatureSession?
    private var cpuTimer: Timer?
    private var generation = UUID()
    private var samplingSince: TimeInterval?
    private var suspended = false
    private var cpuDevice: UUID?
    private var confirmedMode: CoolingMode?
    private var cpuWriting = false
    private var nextUserAction: (() -> Void)?
    private var mustVerifyMode = false
    private var requestedMode: CoolingMode?
    private var retryAfter: TimeInterval = 0
    private var quitting = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private let log = Logger(subsystem: "local.cooler8pro.controller", category: "bluetooth")
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var characteristics: [CoolerChannel: CBCharacteristic] = [:]
    private var timeout: Timer?
    private var pollTimer: Timer?
    private var pending: [Operation] = []
    private var inFlight: Operation?
    private var preflightScan = false
    private let lastDeviceKey = "lastConnectedCoolerIdentifier"
    private var startupDevice: UUID?
    private var scanTarget: UUID?
    private var disconnectMessage: String?
    private var lastRPMNotification: Date?
    private var lastWattsNotification: Date?
    private var lastOutputState: UInt8?

    var adapterMessage: String? {
        switch adapter {
        case .poweredOff: "请在系统设置中打开蓝牙。"
        case .unauthorized: "请在系统设置 → 隐私与安全性 → 蓝牙中允许本应用访问。"
        case .unsupported: "这台 Mac 不支持低功耗蓝牙。"
        case .resetting: "系统正在重置蓝牙，请稍后重试。"
        default: nil
        }
    }

    func reconnectAtLaunch() {
        guard central == nil,
              let storedID = UserDefaults.standard.string(forKey: lastDeviceKey),
              let identifier = UUID(uuidString: storedID) else { return }
        startupDevice = identifier
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func scan() {
        guard phase == .idle else { return }
        startupDevice = nil
        if central == nil {
            preflightScan = true
            central = CBCentralManager(delegate: self, queue: nil)
            return
        }
        startScanning()
    }

    private func startScanning(for identifier: UUID? = nil) {
        guard phase == .idle, adapter == .poweredOn, let central else { return }
        scanTarget = identifier
        devices = []
        message = nil
        phase = .scanning
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        armTimeout(seconds: 10) { [weak self] in
            guard let self, self.phase == .scanning else { return }
            self.stopScan()
            if self.devices.isEmpty {
                self.message = identifier == nil
                    ? "未发现散热器。请确认设备已通电并断开手机「头玩」。"
                    : "未找到上次连接的散热器。请确认设备已通电，再搜索。"
            }
            self.log.info("Scan ended with \(self.devices.count) matching device(s)")
        }
    }

    func stopScan() {
        guard phase == .scanning else { return }
        central?.stopScan()
        scanTarget = nil
        clearTimeout()
        phase = .idle
    }

    func connect(_ device: Device) {
        connect(to: device.peripheral)
    }

    private func connect(to target: CBPeripheral) {
        guard phase == .idle || phase == .scanning, adapter == .poweredOn else { return }
        stopScan()
        if cpuDevice != target.identifier { leaveCPU() }
        message = nil
        peripheral = target
        target.delegate = self
        phase = .connecting
        central?.connect(target)
        armTimeout(seconds: 12) { [weak self] in
            self?.endConnection("连接超时。请确认手机端已断开散热器，再重新搜索。")
        }
    }

    func disconnect() {
        endConnection(nil)
    }

    func canWrite(_ channel: CoolerChannel) -> Bool {
        phase == .ready && !quitting && (!isApplying || (cpuWriting && channel == .power)) && hasWrite(channel)
    }

    func canSelect(_ mode: CoolingMode) -> Bool {
        guard phase == .ready, !quitting, (!isApplying || cpuWriting),
              hasWrite(.automatic), hasWrite(.boost) else { return false }
        if mode == .cpu { return hasWrite(.fan) && [.fan, .automatic, .boost, .power].allSatisfy(canRead) }
        return mode != .boost || !snapshot.boostLimited
    }

    func setCooling(_ enabled: Bool) {
        if cpuWriting {
            deferUserAction { [weak self] in self?.setCooling(enabled) }
            return
        }
        submit([(.power, Data([enabled ? 2 : 3]))])
    }

    func setFan(_ level: Int) {
        guard snapshot.mode != .automatic, snapshot.mode != .boost,
              CoolerProtocol.fanGears.indices.contains(level - 1),
              level <= (snapshot.fanLimit ?? CoolerProtocol.fanGears.count) else { return }
        submit([(.fan, Data([CoolerProtocol.fanGears[level - 1]]))])
    }

    func setMode(_ mode: CoolingMode) {
        guard canSelect(mode) else { return }
        if cpuWriting {
            leaveCPU()
            deferUserAction { [weak self] in self?.setMode(mode) }
            return
        }
        if mode == .cpu {
            cpuSelected = true
            cpuDevice = peripheral?.identifier
            startCPU()
            return
        }
        leaveCPU()
        writeMode(mode)
    }

    private func deferUserAction(_ action: @escaping () -> Void) {
        nextUserAction = action
        pending.removeAll { if case .write = $0 { return true }; return false }
    }

    private func writeMode(_ mode: CoolingMode) {
        switch mode {
        case .cpu: return
        case .manual:
            submit([(.boost, Data([0])), (.automatic, Data([0]))])
        case .automatic:
            submit([(.boost, Data([0])), (.automatic, Data([1]))])
        case .boost:
            submit([(.automatic, Data([0])), (.boost, Data([1]))])
        }
    }

    func saveCurve(_ newCurve: CPUCurve) {
        guard let valid = newCurve.normalized else { return }
        curve = valid
        curve.save()
        regulator.resetCurve()
        evaluateCPU()
    }

    private func clearSamples() {
        generation = UUID()
        samplingSince = nil
        regulator = CPURegulator()
        cpuTemperature = nil
        cpuTarget = nil
        retryAfter = 0
    }

    private func stopSampling() {
        cpuTimer?.invalidate()
        cpuTimer = nil
        temperatureSession = nil
        clearSamples()
    }

    private func leaveCPU() {
        stopSampling()
        cpuSelected = false
        cpuDevice = nil
        mustVerifyMode = false
        confirmedMode = nil
        requestedMode = nil
    }

    func sleepCPU() {
        suspended = true
        stopSampling()
    }

    func wakeCPU() {
        suspended = false
        if cpuSelected && phase == .ready { startCPU() }
    }

    private func startCPU() {
        stopSampling()
        guard phase == .ready, cpuSelected, !suspended, !quitting else { return }
        guard snapshot.cooling == true else {
            updateCPUStatus("等待开启散热")
            return
        }
        temperatureSession = CPUTemperatureSession()
        cpuStatus = "正在读取 CPU 温度"
        cpuTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.sampleCPU() }
        sampleCPU()
    }

    private func sampleCPU() {
        guard let session = temperatureSession else { return }
        if let samplingSince {
            if now - samplingSince >= 10 {
                regulator.sample(nil, at: now)
                cpuTemperature = nil
                evaluateCPU()
            }
            return
        }
        samplingSince = now
        let token = generation
        DispatchQueue.global(qos: .utility).async {
            let value = session.read()
            DispatchQueue.main.async { [weak self] in
                guard let self, token == self.generation else { return }
                self.samplingSince = nil
                self.regulator.sample(value, at: self.now)
                let displayed = self.regulator.temperature.map { ($0 * 10).rounded() / 10 }
                if self.cpuTemperature != displayed { self.cpuTemperature = displayed }
                self.evaluateCPU()
            }
        }
    }

    private func updateCPUStatus(_ value: String) {
        if cpuStatus != value { cpuStatus = value }
    }

    private func evaluateCPU() {
        guard cpuSelected, phase == .ready, snapshot.cooling == true,
              !suspended, !quitting else { return }
        let target = regulator.target(curve, at: now)
        if cpuTarget != target { cpuTarget = target }
        guard !isApplying, inFlight == nil, now >= retryAfter else { return }
        if let confirmedMode, let actual = snapshot.mode, actual != confirmedMode {
            leaveCPU()
            return
        }
        let desired: CoolingMode
        if regulator.needsFallback { desired = .automatic }
        else if cpuTarget != nil { desired = .manual }
        else {
            updateCPUStatus(confirmedMode == .automatic ? "设备自动温控中 · 等待 CPU 温度" : "等待有效 CPU 温度")
            return
        }

        if mustVerifyMode || snapshot.mode != desired {
            cpuWriting = true
            requestedMode = desired
            cpuStatus = desired == .automatic ? "正在切换设备自动温控" : "正在接管档位"
            writeMode(desired)
            return
        }
        confirmedMode = desired
        if desired == .automatic {
            updateCPUStatus("设备自动温控中 · 等待 CPU 温度")
        } else if let cpuTarget {
            updateCPUStatus("按 CPU 温度调档")
            let level = min(cpuTarget, snapshot.fanLimit ?? 9)
            if snapshot.fanLevel != level {
                cpuWriting = true
                setFan(level)
            }
        }
    }

    // Wait for the current transaction before handing control back on normal quit.
    func handOffForQuit(_ done: @escaping () -> Void) -> Bool {
        guard cpuSelected, phase == .ready, snapshot.cooling == true else { return false }
        quitting = true
        stopSampling()
        let deadline = now + 8
        var sent = false
        func check() {
            guard phase == .ready, snapshot.cooling == true, now < deadline else { done(); return }
            if !isApplying {
                if (snapshot.mode == .automatic && !mustVerifyMode) || sent { done(); return }
                sent = true
                writeMode(.automatic)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { check() }
        }
        DispatchQueue.main.async { check() }
        return true
    }

    func setLighting(_ mode: LightingMode, color: RGB) {
        submit([(.lighting, mode.payload(color: color))])
    }

    private func hasWrite(_ channel: CoolerChannel) -> Bool {
        characteristics[channel]?.properties.contains(.write) == true
    }

    private func canRead(_ channel: CoolerChannel) -> Bool {
        characteristics[channel]?.properties.contains(.read) == true
    }

    private func submit(_ changes: [(CoolerChannel, Data)]) {
        guard phase == .ready, !isApplying, changes.allSatisfy({ hasWrite($0.0) }) else { return }
        message = nil
        isApplying = true
        pending.append(contentsOf: changes.map { .write($0.0, $0.1) })
        pending.append(contentsOf: changes.map(\.0).filter(canRead).map(Operation.read))
        runNext()
    }

    private func runNext() {
        guard inFlight == nil, let peripheral, phase == .loading || phase == .ready else { return }
        guard !pending.isEmpty else {
            let finished = isApplying
            if finished { isApplying = false }
            cpuWriting = false
            if let requestedMode {
                self.requestedMode = nil
                if message == nil && snapshot.mode == requestedMode {
                    mustVerifyMode = false
                    confirmedMode = requestedMode
                } else {
                    mustVerifyMode = true
                    confirmedMode = nil
                    cpuStatus = requestedMode == .automatic ? "自动温控切换未确认" : "CPU 接管未确认"
                    retryAfter = now + 10
                }
            } else if finished && cpuSelected && message != nil {
                retryAfter = now + 10
                cpuStatus = "设备设置未确认，稍后重试"
            }
            if let action = nextUserAction {
                nextUserAction = nil
                action()
                return
            }
            if phase == .loading {
                UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: lastDeviceKey)
                phase = .ready
                startPolling()
                if cpuSelected { startCPU() }
            }
            return
        }
        let operation = pending.removeFirst()
        if case let .write(channel, payload) = operation, let first = payload.first {
            if cpuWriting && (!cpuSelected || suspended || snapshot.cooling != true ||
                              (channel == .fan && snapshot.mode != .manual)) {
                cancelWrites(message: "已暂停 CPU 调档")
                runNext()
                return
            }
            let boostedWhileLimited = channel == .boost && first == 1 && snapshot.boostLimited
            let fanExceedsLimit = channel == .fan && first > CoolerProtocol.fanGears[
                (snapshot.fanLimit ?? CoolerProtocol.fanGears.count) - 1
            ]
            if boostedWhileLimited || fanExceedsLimit {
                cancelWrites(message: "设备当前处于供电限档，无法使用所选设置。")
                runNext()
                return
            }
        }
        guard let characteristic = characteristics[operation.channel] else {
            endConnection("设备特征已变更，请重新连接。")
            return
        }
        inFlight = operation
        armTimeout(seconds: 5) { [weak self] in
            self?.endConnection("设备通信超时，请重新连接以读取当前状态。")
        }
        switch operation {
        case .read:
            peripheral.readValue(for: characteristic)
        case .subscribe:
            peripheral.setNotifyValue(true, for: characteristic)
        case let .write(_, data):
            peripheral.writeValue(data, for: characteristic, type: .withResponse)
        }
    }

    private func cancelWrites(message: String) {
        self.message = message
        pending.removeAll { operation in
            if case .write = operation { return true }
            return false
        }
    }

    private func finishOperation(error: Error?) {
        guard let operation = inFlight else { return }
        clearTimeout()
        inFlight = nil
        if let error {
            log.error("GATT \(operation.channel.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
            switch operation {
            case let .write(channel, _):
                cancelWrites(message: "「\(channel.title)」写入失败，请重试。")
            case let .read(channel) where channel.setting && isApplying && message == nil:
                message = "暂时无法读回「\(channel.title)」的状态。"
            default:
                break
            }
        }
        runNext()
    }

    private func setupOperations() {
        let telemetry = CoolerChannel.allCases.filter { !$0.setting }
        let subscriptions = telemetry.filter { channel in
            guard let properties = characteristics[channel]?.properties else { return false }
            return properties.contains(.notify) || properties.contains(.indicate)
        }
        let readable = CoolerChannel.allCases.filter(canRead)
        pending = subscriptions.map(Operation.subscribe) + readable.map(Operation.read)
        runNext()
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            guard let self, self.phase == .ready, self.inFlight == nil, !self.isApplying else { return }
            let now = Date()
            let signals: [(Date?, [CoolerChannel])] = [
                (self.lastRPMNotification, [.rpm, .legacyRPM]),
                (self.lastWattsNotification, [.watts, .legacyWatts])
            ]
            if self.cpuSelected {
                self.pending.append(contentsOf: [CoolerChannel.power, .boost, .automatic]
                    .filter(self.canRead).map(Operation.read))
            }
            for (lastNotification, channels) in signals {
                guard now.timeIntervalSince(lastNotification ?? .distantPast) > 5,
                      let channel = channels.first(where: self.canRead) else { continue }
                self.pending.append(.read(channel))
            }
            self.runNext()
        }
    }

    private func armTimeout(seconds: TimeInterval, action: @escaping () -> Void) {
        clearTimeout()
        timeout = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in action() }
    }

    private func clearTimeout() {
        timeout?.invalidate()
        timeout = nil
    }

    private func clearSession() {
        stopSampling()
        requestedMode = nil
        cpuWriting = false
        nextUserAction = nil
        if cpuSelected { cpuStatus = "连接中断，无法切换" }
        clearTimeout()
        pollTimer?.invalidate()
        pollTimer = nil
        pending = []
        inFlight = nil
        characteristics = [:]
        isApplying = false
        snapshot = CoolerSnapshot()
        lastRPMNotification = nil
        lastWattsNotification = nil
        lastOutputState = nil
    }

    private func endConnection(_ reason: String?) {
        guard let peripheral, phase != .disconnecting else { return }
        clearSession()
        disconnectMessage = reason
        phase = .disconnecting
        central?.cancelPeripheralConnection(peripheral)
        armTimeout(seconds: 5) { [weak self] in self?.releasePeripheral(message: reason) }
    }

    private func releasePeripheral(message: String?) {
        clearSession()
        peripheral?.delegate = nil
        peripheral = nil
        disconnectMessage = nil
        devices = []
        self.message = message
        phase = .idle
    }

    private func receive(_ data: Data, channel: CoolerChannel, asNotification: Bool) {
        if channel == .status, data.first == 5, let load = data.dropFirst().first, load != lastOutputState {
            lastOutputState = load
            if phase == .ready {
                for setting in [CoolerChannel.power, .boost, .automatic] where canRead(setting) {
                    let read = Operation.read(setting)
                    if inFlight != read && !pending.contains(read) { pending.append(read) }
                }
                runNext()
            }
        }
        var next = snapshot
        guard next.apply(data, from: channel) else {
            if isApplying && channel.setting { message = "设备返回了无效的设置读数。" }
            return
        }
        if next != snapshot {
            let powerChanged = snapshot.cooling != next.cooling
            snapshot = next
            if powerChanged && cpuSelected && phase == .ready { startCPU() }
        }
        guard asNotification else { return }
        if channel == .rpm || channel == .legacyRPM || (channel == .status && data.first == 8) {
            lastRPMNotification = Date()
        }
        if channel == .watts || channel == .legacyWatts || (channel == .status && data.first == 9) {
            lastWattsNotification = Date()
        }
    }

    private func channel(for characteristic: CBCharacteristic) -> CoolerChannel? {
        CoolerChannel.allCases.first { characteristics[$0] === characteristic }
    }
}

extension CoolerBluetooth: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        adapter = central.state
        if central.state == .poweredOn, let identifier = startupDevice {
            startupDevice = nil
            log.info("Restoring the last connected cooler at launch")
            if let saved = central.retrievePeripherals(withIdentifiers: [identifier]).first {
                connect(to: saved)
            } else {
                startScanning(for: identifier)
            }
        } else if central.state == .poweredOn, preflightScan {
            preflightScan = false
            scan()
        } else if central.state != .poweredOn {
            log.info("Adapter state changed to \(central.state.rawValue)")
            if phase == .scanning { stopScan() }
            if peripheral != nil { releasePeripheral(message: nil) }
            devices = []
            if central.state != .unknown && central.state != .resetting {
                preflightScan = false
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard phase == .scanning else { return }
        if let connectable = advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber,
           !connectable.boolValue { return }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        guard CoolerProtocol.matchesAdvertisement(name: name, manufacturer: manufacturer,
                                                  services: Set(services.map { CoolerProtocol.shortUUID($0.uuidString) }))
        else { return }
        if let scanTarget {
            if peripheral.identifier == scanTarget { connect(to: peripheral) }
            return
        }
        let device = Device(peripheral: peripheral, rssi: RSSI.intValue)
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            if abs(devices[index].rssi - device.rssi) > 4 { devices[index] = device }
        } else {
            devices.append(device)
            log.info("Discovered a matching cooler")
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral === peripheral, phase == .connecting else { return }
        phase = .loading
        peripheral.discoverServices([CBUUID(string: CoolerProtocol.service)])
        armTimeout(seconds: 10) { [weak self] in
            self?.endConnection("读取设备服务超时，请重新连接。")
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral === peripheral else { return }
        releasePeripheral(message: phase == .disconnecting ? disconnectMessage : "连接失败，请重新搜索散热器。")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral === peripheral else { return }
        releasePeripheral(message: phase == .disconnecting ? disconnectMessage : "散热器连接已断开。")
    }
}

extension CoolerBluetooth: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral === peripheral, phase == .loading else { return }
        guard error == nil, let service = peripheral.services?.first(where: {
            $0.uuid == CBUUID(string: CoolerProtocol.service)
        }) else {
            endConnection("未找到 8 Pro 控制服务，请重启散热器后再连接。")
            return
        }
        peripheral.discoverCharacteristics(CoolerChannel.allCases.map { CBUUID(string: $0.rawValue) }, for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral === peripheral, phase == .loading else { return }
        clearTimeout()
        for characteristic in service.characteristics ?? [] {
            if let channel = CoolerChannel(rawValue: CoolerProtocol.shortUUID(characteristic.uuid.uuidString)) {
                characteristics[channel] = characteristic
            }
        }
        guard error == nil, hasWrite(.power), hasWrite(.fan), hasWrite(.lighting) else {
            endConnection("设备缺少 8 Pro 所需的散热控制特征。")
            return
        }
        setupOperations()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard self.peripheral === peripheral, let channel = channel(for: characteristic),
              inFlight == .subscribe(channel) else { return }
        finishOperation(error: error)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, let channel = channel(for: characteristic) else { return }
        let isRead = inFlight == .read(channel)
        if error == nil, let data = characteristic.value {
            receive(data, channel: channel, asNotification: !isRead)
        }
        if isRead { finishOperation(error: error) }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, let channel = channel(for: characteristic),
              case let .write(target, data) = inFlight, target == channel else { return }
        if error == nil && !canRead(channel) { receive(data, channel: channel, asNotification: false) }
        finishOperation(error: error)
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard self.peripheral === peripheral, invalidatedServices.contains(where: {
            $0.uuid == CBUUID(string: CoolerProtocol.service)
        }) else { return }
        endConnection("散热器重新初始化了蓝牙服务，请重新连接。")
    }
}
