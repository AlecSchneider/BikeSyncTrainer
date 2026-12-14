import CoreBluetooth
import Foundation
import Observation

enum Sensor: String, Identifiable, CaseIterable {
    case bike, controls, heart

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .bike: "Smart trainer"
        case .controls: "Handlebars"
        case .heart: "Heart rate"
        }
    }

    var symbol: String {
        switch self {
        case .bike: "bicycle"
        case .controls: "gamecontroller.fill"
        case .heart: "heart.fill"
        }
    }

    var help: LocalizedStringResource {
        switch self {
        case .bike: "Wake your KICKR or FTMS trainer by pedaling."
        case .controls: "Press a button on your Zwift Ride handlebars."
        case .heart: "Put on your Bluetooth heart rate strap."
        }
    }
}

@MainActor private enum Gatt {
    static let indoorBike = CBUUID(string: "2AD2")
    static let power = CBUUID(string: "2A63")
    static let bpm = CBUUID(string: "2A37")
    static let ftms = CBUUID(string: "2AD9")
    static let range = CBUUID(string: "2AD6")
    static let kickr = CBUUID(string: "A026E005-0A7D-4AB3-97FA-F1500F9FEB8B")
    static let buttons = CBUUID(string: "00000002-19CA-4651-86E5-FA29DCDD09D1")
    static let handshake = CBUUID(string: "00000003-19CA-4651-86E5-FA29DCDD09D1")
    static let reply = CBUUID(string: "00000004-19CA-4651-86E5-FA29DCDD09D1")

    static func services(_ sensor: Sensor) -> [CBUUID] {
        switch sensor {
        case .bike: ["1818", "1826", "A026EE01-0A7D-4AB3-97FA-F1500F9FEB8B"].map(CBUUID.init(string:))
        case .controls: [CBUUID(string: "FC82"), CBUUID(string: "00000001-19CA-4651-86E5-FA29DCDD09D1")]
        case .heart: [CBUUID(string: "180D")]
        }
    }
}

@Observable @MainActor
final class Bluetooth: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    struct Nearby: Identifiable {
        let id: UUID
        let name: String
        let peripheral: CBPeripheral
    }

    private(set) var nearby: [Nearby] = []
    private(set) var connected: [Sensor: String] = [:]
    private(set) var status: LocalizedStringResource?
    private(set) var connecting: Set<Sensor> = []
    private(set) var canControl = false
    private(set) var moving = false
    private(set) var acknowledged: Int?
    var knownResistance: Int? { pending == nil ? acknowledged : nil }
    private(set) var watts: Int?
    private(set) var rpm: Int?
    private(set) var bpm: Int?
    var onShift: ((Int) -> Void)?
    var onControlLost: (() -> Void)?
    /// Asked when the trainer acknowledges a write and a newer level is waiting. The level is
    /// sent only if this still allows it, so a stale automatic target isn't applied late.
    var allowsQueued: (() -> Bool)?

    private var central: CBCentralManager?
    private var scanning: Sensor?
    private var devices: [Sensor: Nearby] = [:]
    private var started: [Sensor: Date] = [:]
    private var power = CyclingPower()
    private var pedaling = Pedaling()
    private var shifter = RideShifter()
    private var lastPower = Date.distantPast
    private var lastCadence = Date.distantPast
    private var lastHeart = Date.distantPast
    private var point: CBCharacteristic?
    private var servicesRemaining = 0
    private var control: TrainerControl?
    private var handshake: CBCharacteristic?
    private var buttonsReady = false
    private var replyReady = false
    private var pending: TrainerWrite?

    func scan(_ sensor: Sensor) {
        scanning = sensor
        nearby = []
        status = nil
        if let central { centralManagerDidUpdateState(central) }
        else { central = CBCentralManager(delegate: self, queue: .main) }
    }

    func stopScanning() {
        scanning = nil
        if central?.state == .poweredOn { central?.stopScan() }
        nearby = []
    }

    func connect(_ device: Nearby, as sensor: Sensor) {
        guard central?.state == .poweredOn, !devices.values.contains(where: { $0.id == device.id }) else { return }
        disconnect(sensor)
        stopScanning()
        devices[sensor] = device
        connecting.insert(sensor)
        started[sensor] = Date()
        central?.connect(device.peripheral)
    }

    func disconnect(_ sensor: Sensor) {
        if let device = devices.removeValue(forKey: sensor) {
            device.peripheral.delegate = nil
            if central?.state == .poweredOn { central?.cancelPeripheralConnection(device.peripheral) }
        }
        connected[sensor] = nil
        connecting.remove(sensor)
        started[sensor] = nil
        switch sensor {
        case .bike:
            resetControl()
            power = CyclingPower()
            pedaling = Pedaling()
            moving = false
            watts = nil
            rpm = nil
        case .controls:
            handshake = nil
            shifter = RideShifter()
            buttonsReady = false
            replyReady = false
        case .heart: bpm = nil
        }
    }

    func stop() {
        stopScanning()
        for sensor in Sensor.allCases { disconnect(sensor) }
        central?.delegate = nil
        central = nil
    }

    func expire(now: Date) {
        if now.timeIntervalSince(lastCadence) > 4 { rpm = nil }
        if now.timeIntervalSince(lastPower) > 4 { watts = nil }
        checkMotion(at: now)
        if now.timeIntervalSince(lastHeart) > 10 { bpm = nil }
        if let pending, now.timeIntervalSince(pending.sent) > 5 {
            resetControl()
            status = "Trainer did not respond. Reconnect before adjusting resistance."
        }
        for (sensor, start) in started where now.timeIntervalSince(start) > 15 {
            disconnect(sensor)
            status = "Connection timed out. Wake the device and try again."
        }
    }

    @discardableResult
    func cancelQueued() -> Int? { pending?.discardQueued() }

    private func checkMotion(at now: Date, reading: TrainerReading? = nil) {
        let continuous = reading.map { pedaling.update($0, at: now) } ?? pedaling.active(at: now)
        if moving && !continuous {
            cancelQueued()
            onControlLost?()
        }
        moving = pedaling.active(at: now)
    }

    func setResistance(_ value: Int) {
        checkMotion(at: Date())
        guard canControl, moving, let control else { return }
        if pending != nil { pending?.queued = value }
        else { send(control.command(for: value), value: value) }
    }

    private func send(_ bytes: [UInt8], value: Int? = nil) {
        guard let point, let bike = devices[.bike]?.peripheral else { return }
        pending = TrainerWrite(opcode: bytes[0], sent: Date(), value: value)
        write(bytes, to: point, on: bike)
    }

    private func write(_ bytes: [UInt8], to characteristic: CBCharacteristic, on peripheral: CBPeripheral) {
        let type: CBCharacteristicWriteType = characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(Data(bytes), for: characteristic, type: type)
    }

    private func resetControl() {
        control = nil
        point = nil
        servicesRemaining = 0
        pending = nil
        canControl = false
        acknowledged = nil
        onControlLost?()
    }

    private func sensor(for peripheral: CBPeripheral) -> Sensor? {
        devices.first { $0.value.peripheral === peripheral }?.key
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            for sensor in Sensor.allCases { disconnect(sensor) }
            switch central.state {
            case .poweredOff: status = "Turn on Bluetooth to pair devices."
            case .unauthorized: status = "Allow Bluetooth access in Settings."
            case .unsupported: status = "Bluetooth isn’t available on this device."
            default: break
            }
            return
        }
        guard let scanning else { return }
        status = nil
        central.scanForPeripherals(withServices: Gatt.services(scanning))
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard scanning != nil, !nearby.contains(where: { $0.id == peripheral.identifier }) else { return }
        var name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        var priority = false
        if scanning == .controls {
            let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
            let advertised = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
            guard !advertised.contains(where: Gatt.services(.bike).contains),
                  devices[.bike]?.id != peripheral.identifier,
                  let type = RideShifter.receiver(name: name, manufacturer: manufacturer.map { Array($0) }) else { return }
            priority = type == 8
            if type != 0 { name = "\(name ?? "Zwift Ride") · \(type)" }
        }
        let device = Nearby(id: peripheral.identifier, name: name ?? String(peripheral.identifier.uuidString.prefix(8)),
                            peripheral: peripheral)
        nearby.insert(device, at: priority ? 0 : nearby.count)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let sensor = sensor(for: peripheral) else { return }
        peripheral.delegate = self
        peripheral.discoverServices(Gatt.services(sensor) + (sensor == .controls ? Gatt.services(.bike) : []))
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard let sensor = sensor(for: peripheral) else { return }
        disconnect(sensor)
        status = "Couldn’t connect. Check the device and try again."
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard let sensor = sensor(for: peripheral) else { return }
        disconnect(sensor)
        status = "Device disconnected. Pair it again to reconnect."
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let sensor = sensor(for: peripheral) else { return }
        guard error == nil, let services = peripheral.services, !services.isEmpty else {
            disconnect(sensor)
            status = "No compatible services found."
            return
        }
        if sensor == .controls && services.contains(where: { Gatt.services(.bike).contains($0.uuid) }) {
            disconnect(sensor)
            status = "Choose a handlebar controller instead of a trainer."
            return
        }
        if sensor == .bike { servicesRemaining = services.count }
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let sensor = sensor(for: peripheral) else { return }
        if sensor == .bike, servicesRemaining > 0 {
            servicesRemaining -= 1
            if servicesRemaining == 0 { selectControl(on: peripheral) }
        }
        guard error == nil else { return }
        for item in service.characteristics ?? [] {
            let uuid = item.uuid
            if sensor == .controls && uuid == Gatt.handshake {
                handshake = item
                startControls(peripheral)
            } else if sensor == .bike && uuid == Gatt.range {
                peripheral.readValue(for: item)
            }
            let supported: [CBUUID] = switch sensor {
            case .bike: [Gatt.power, Gatt.indoorBike]
            case .controls: [Gatt.buttons, Gatt.reply]
            case .heart: [Gatt.bpm]
            }
            if supported.contains(uuid) && !item.properties.intersection([.notify, .indicate]).isEmpty {
                peripheral.setNotifyValue(true, for: item)
            }
        }
    }

    private func selectControl(on bike: CBPeripheral) {
        // Discover every service before choosing. KICKR Core may expose both protocols.
        let points = (bike.services ?? []).flatMap { $0.characteristics ?? [] }.filter {
            !$0.properties.intersection([.write, .writeWithoutResponse]).isEmpty &&
            !$0.properties.intersection([.notify, .indicate]).isEmpty
        }
        guard let selected = points.first(where: { $0.uuid == Gatt.kickr })
                ?? points.first(where: { $0.uuid == Gatt.ftms }) else { return }
        point = selected
        if selected.uuid == Gatt.kickr { control = .kickr }
        bike.setNotifyValue(true, for: selected)
    }

    private func ready(_ sensor: Sensor) {
        connecting.remove(sensor)
        started[sensor] = nil
        connected[sensor] = devices[sensor]?.name
    }

    private func startControls(_ peripheral: CBPeripheral) {
        guard buttonsReady, replyReady, let handshake,
              !handshake.properties.intersection([.write, .writeWithoutResponse]).isEmpty
            else { return }
        write(Array("RideOn".utf8), to: handshake, on: peripheral)
        ready(.controls)
    }

    private func requestControl() {
        guard let point, point.isNotifying, let control, pending == nil, !canControl else { return }
        send(control.request)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor item: CBCharacteristic, error: Error?) {
        guard let sensor = sensor(for: peripheral) else { return }
        guard error == nil && item.isNotifying else {
            if item === point { resetControl() }
            return
        }
        switch item.uuid {
        case Gatt.power, Gatt.indoorBike, Gatt.bpm: ready(sensor)
        case Gatt.buttons:
            buttonsReady = true
            startControls(peripheral)
        case Gatt.reply:
            replyReady = true
            startControls(peripheral)
        case Gatt.kickr, Gatt.ftms:
            guard point === item else { return }
            requestControl()
        default: break
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor item: CBCharacteristic, error: Error?) {
        guard error != nil, let sensor = sensor(for: peripheral) else { return }
        if sensor == .bike { resetControl() }
        else { disconnect(sensor) }
        status = "Device rejected a command. Reconnect to try again."
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor item: CBCharacteristic, error: Error?) {
        guard sensor(for: peripheral) != nil, error == nil, let data = item.value else { return }
        let bytes = Array(data)
        switch item.uuid {
        case Gatt.power, Gatt.indoorBike:
            guard let reading = item.uuid == Gatt.power ? power.read(bytes) : TrainerReading.ftms(bytes) else { return }
            let now = Date()
            checkMotion(at: now, reading: reading)
            if let value = reading.watts {
                watts = value
                lastPower = now
            }
            if let value = reading.rpm {
                rpm = value
                lastCadence = now
            }
        case Gatt.bpm:
            bpm = TrainerReading.heartRate(bytes)
            lastHeart = Date()
        case Gatt.range:
            guard control == nil else { return }
            control = TrainerControl.range(bytes)
            requestControl()
        case Gatt.kickr, Gatt.ftms:
            guard item === point, let control, let command = pending,
                  let accepted = control.result(bytes, for: command.opcode) else { return }
            pending = nil
            guard accepted else {
                resetControl()
                status = "Resistance unavailable. Disconnect other trainer apps and reconnect."
                return
            }
            canControl = true
            acknowledged = command.value
            if let next = command.queued, allowsQueued?() == true {
                setResistance(next)
            }
        case Gatt.buttons:
            let step = shifter.step(bytes)
            if step != 0 { onShift?(step) }
        default: break
        }
    }
}
