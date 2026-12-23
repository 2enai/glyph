import CoreBluetooth
import GlyphCore
import Observation
import os

/// The recorder this Mac listens to.
struct BeanRecord: Codable, Equatable {
    var serial: String
    var ownership: Bean.Ownership?
    /// Off leaves it to the phone.
    var isOn = true
}

/// Finds the soundcore Work recorder over Bluetooth, stays connected to it and passes on its button
/// and its sound. The recorder has room for one connection, so the phone cannot use it meanwhile.
@MainActor @Observable
final class BeanLink: NSObject {
    enum State: Equatable {
        case off, searching, connecting
        /// Several are near and none is known.
        case choosing
        /// It belongs to an account, which has to let it go first.
        case taken
        /// It belongs to nobody and wants an owner.
        case free
        case waitingForButton
        case ready
        case notAllowed, bluetoothOff
    }
    enum Event { case started, sound([Float]), stopped, lost }
    struct Found: Identifiable { let id: UUID; let name: String; let peripheral: CBPeripheral; let isOwned: Bool?; let strength: Int }

    private(set) var state = State.off
    private(set) var info: Bean.Info?
    private(set) var found: [Found] = []
    private(set) var record: BeanRecord?
    @ObservationIgnored var onEvent: (Event) -> Void = { _ in }
    @ObservationIgnored var onRecord: (BeanRecord?) -> Void = { _ in }

    /// Made when it is first needed, because macOS asks for permission at that moment.
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var isOwned: Bool?
    @ObservationIgnored private var writer: CBCharacteristic?
    @ObservationIgnored private var beginning: [Data]?
    /// When something was last asked of it, for the log.
    @ObservationIgnored private var askedAt = Date()
    @ObservationIgnored private var hasSound = false
    @ObservationIgnored private var conversation: BeanConversation?
    @ObservationIgnored private var reader: OpusReader?
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// Recorders that turned out to be somebody else's.
    @ObservationIgnored private var strangers: Set<UUID> = []
    private static let log = Logger(subsystem: "com.2en.glyph", category: "recorder")

    var isRecording: Bool { conversation?.isRecording == true }

    // MARK: Commands

    func resume(_ record: BeanRecord?) {
        self.record = record
        if record?.isOn == true { connect() }
    }

    func connect() {
        strangers = []
        if record?.isOn == false { remember { $0.isOn = true } }
        search()
    }

    /// Lets go of it, so that the phone can have it.
    func disconnect() {
        if record != nil { remember { $0.isOn = false } }
        hangUp(.off)
    }

    func choose(_ choice: Found) { connect(to: choice) }

    /// Makes this Mac the owner, once somebody presses the button of the case.
    func claim() {
        guard state == .free else { return }
        state = .waitingForButton
        conversation?.claim()
        after(65) { link in if link.state == .waitingForButton { link.search() } }
    }

    /// Gives it back, so that Feishu can have it again.
    func release() { conversation?.release() }

    /// Nobody wants to know what is said until the button is pressed again. The recorder goes on.
    func ignore() { conversation?.isListening = false }
    func stopRecording() { conversation?.stopRecording() }

    /// Puts the interface into a given state for `--shots`.
    func stage(_ state: State, _ info: Bean.Info? = nil) { (self.state, self.info) = (state, info) }

    /// What was said before the first sound arrived, from the recording that just ended. Empty when
    /// it does not come in time.
    func fetchBeginning() async -> [Float] {
        // Ended on the keyboard, the recorder hears of it only now. It also has to finish the recording.
        for _ in 0..<25 where isRecording || conversation?.sound != nil { try? await Task.sleep(for: .milliseconds(20)) }
        beginning = nil
        askedAt = Date()
        guard state == .ready, conversation?.fetchBeginning() == true else { return [] }
        for _ in 0..<75 where beginning == nil && state == .ready { try? await Task.sleep(for: .milliseconds(20)) }
        Self.log.notice("beginning: \(self.beginning?.count ?? 0) packets after \(self.sinceAsked) ms")
        return beginning.flatMap { OpusReader()?.samples(from: $0) } ?? []
    }

    private var sinceAsked: Int { Int(Date().timeIntervalSince(askedAt) * 1000) }

    // MARK: Finding it

    private func search() {
        drop()
        found = []
        info = nil
        state = .searching
        guard let central else {
            central = CBCentralManager(delegate: self, queue: .main)
            return
        }
        switch central.state {
        case .poweredOn:
            let service = CBUUID(string: Bean.service)
            for peripheral in central.retrieveConnectedPeripherals(withServices: [service]) {
                discovered(Found(id: peripheral.identifier, name: "soundcore Work", peripheral: peripheral, isOwned: nil, strength: 0))
            }
            guard state == .searching else { return }
            // Asking for its service keeps everything else around from waking us up. In case that
            // finds nothing, look at all there is.
            central.scanForPeripherals(withServices: [service])
            after(8) { link in
                guard link.state == .searching else { return }
                Self.log.notice("looking at everything around")
                link.central?.stopScan()
                link.central?.scanForPeripherals(withServices: nil)
            }
        case .unauthorized: state = .notAllowed
        case .poweredOff, .unsupported: state = .bluetoothOff
        default: break
        }
    }

    private func discovered(_ new: Found) {
        guard state == .searching || state == .choosing, !strangers.contains(new.id), !found.contains(where: { $0.id == new.id }) else { return }
        Self.log.notice("found one, owned \(String(describing: new.isOwned), privacy: .public)")
        found = (found + [new]).sorted { $0.strength > $1.strength }
        // The serial number tells which one it is, and that takes a connection.
        if record != nil { return connect(to: new) }
        if found.count > 1 { state = .choosing; return }
        after(2) { link in
            if link.state == .searching, link.found.count == 1 { link.connect(to: link.found[0]) }
        }
    }

    private func connect(to choice: Found) {
        central?.stopScan()
        isOwned = choice.isOwned
        peripheral = choice.peripheral
        choice.peripheral.delegate = self
        state = .connecting
        central?.connect(choice.peripheral)
        after(20) { link in
            guard link.state == .connecting else { return }
            Self.log.notice("no answer")
            link.search()
        }
    }

    private func after(_ seconds: Double, _ act: @escaping @MainActor (BeanLink) -> Void) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled, let self { act(self) }
        }
    }

    private func drop() {
        timer?.cancel()
        central?.stopScan()
        if let peripheral {
            peripheral.delegate = nil
            central?.cancelPeripheralConnection(peripheral)
        }
        let wasRecording = isRecording
        (peripheral, writer, conversation, reader) = (nil, nil, nil, nil)
        if wasRecording { onEvent(.lost) }
    }

    private func hangUp(_ next: State) {
        drop()
        found = []
        state = next
    }

    private func remember(_ change: (inout BeanRecord) -> Void) {
        var new = record ?? BeanRecord(serial: info?.serial ?? "")
        change(&new)
        guard new != record else { return }
        record = new
        onRecord(new)
    }

    // MARK: Talking to it

    private func begin() {
        // An owner's key is only for the recorder it came from; `heard` checks which one this is.
        let conversation = BeanConversation(ownership: record?.ownership) { [weak self] data in
            MainActor.assumeIsolated {
                guard let self, let peripheral = self.peripheral, let writer = self.writer else { return }
                peripheral.writeValue(data, for: writer, type: .withResponse)
            }
        }
        // What kind of thing was said and when, never what.
        conversation.onFrame = { frame in
            guard ![0x08, 0x12].contains(frame.id) else { return }
            Self.log.notice("frame \(String(format: "%02X/%02X", Int(frame.type), Int(frame.id)), privacy: .public), \(frame.body.count) bytes")
        }
        self.conversation = conversation
        conversation.begin()
    }

    private func received(_ data: Data) {
        guard let conversation else { return }
        do {
            for event in try conversation.receive(data) { heard(event) }
        } catch {
            Self.log.error("\(String(describing: error), privacy: .public)")
            // While it records, a damaged piece of sound is no reason to lose the rest.
            if state == .connecting || state == .waitingForButton { hangUp(.searching); after(2) { $0.search() } }
        }
    }

    private func heard(_ event: BeanConversation.Event) {
        switch event {
        case .info(let new):
            Self.log.notice("firmware \(new.firmware, privacy: .public), battery \(new.battery), recording \(new.isRecording)")
            if let record, record.serial != new.serial {
                if let peripheral { strangers.insert(peripheral.identifier) }
                return search()
            }
            info = new
        case .needsOwner:
            Self.log.notice("needs an owner, owned \(String(describing: self.isOwned), privacy: .public)")
            // Taking one that has an owner would erase what is on it. The owner has to let it go,
            // and for that the phone has to reach it.
            isOwned == false ? (state = .free) : hangUp(.taken)
            if state == .free { timer?.cancel() }
        case .waitsForButton:
            Self.log.notice("waits for the button")
        case .ready:
            timer?.cancel()
            state = .ready
            let ownership = conversation?.ownership
            remember { $0.isOn = true; $0.ownership = ownership }
            Self.log.notice("ready")
        case .released:
            Self.log.notice("released")
            record = nil
            onRecord(nil)
            hangUp(.off)
        case .started:
            Self.log.notice("started")
            finished()
            askedAt = Date()
            hasSound = false
            reader = OpusReader()
            onEvent(.started)
        case .sound(let packets):
            if sinceAsked < 10_000, let first = conversation?.sound?.firstPacket, !hasSound {
                hasSound = true
                Self.log.notice("first sound after \(self.sinceAsked) ms, packet \(first)")
            }
            if let samples = reader?.samples(from: packets) { onEvent(.sound(samples)) }
        case .stopping:
            if let sound = conversation?.sound {
                Self.log.notice("stopping, first packet \(sound.firstPacket ?? 0), missing \(sound.missing)")
            }
            after(0.3) { $0.finished() }
        case .beginning(let packets):
            beginning = packets
        case .ended:
            finished()
        }
    }

    private func finished() {
        guard reader != nil else { return }
        timer?.cancel()
        reader = nil
        Self.log.notice("ended")
        onEvent(.stopped)
    }
}

// The manager is on the main queue, so all of this arrives there.
extension BeanLink: @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Self.log.notice("bluetooth \(central.state.rawValue)")
        if state != .off, state != .taken { search() }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
        guard services.contains(CBUUID(string: Bean.service)) || name.lowercased().contains("soundcore work") else { return }
        let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let ending = data.map { $0.dropFirst(4).prefix(2).map { String(format: "%02X", $0) }.joined() } ?? String(peripheral.identifier.uuidString.suffix(4))
        discovered(Found(id: peripheral.identifier, name: "soundcore Work \(ending)", peripheral: peripheral, isOwned: Bean.isOwned(manufacturerData: data), strength: rssi.intValue))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        if peripheral === self.peripheral { peripheral.discoverServices([CBUUID(string: Bean.service)]) }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        gone(peripheral, error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        gone(peripheral, error)
    }

    private func gone(_ peripheral: CBPeripheral, _ error: Error?) {
        guard peripheral === self.peripheral else { return }
        Self.log.notice("disconnected: \(error?.localizedDescription ?? "-", privacy: .public)")
        self.peripheral = nil
        // Out of reach, in its case or taken by the phone. Look for it again, not in a hurry.
        hangUp(.searching)
        after(2) { $0.search() }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first else { return }
        peripheral.discoverCharacteristics([CBUUID(string: Bean.writer), CBUUID(string: Bean.reader)], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        writer = service.characteristics?.first { $0.uuid == CBUUID(string: Bean.writer) }
        guard let reader = service.characteristics?.first(where: { $0.uuid == CBUUID(string: Bean.reader) }) else { return }
        peripheral.setNotifyValue(true, for: reader)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.isNotifying, conversation == nil { begin() }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let data = characteristic.value { received(data) }
    }
}
