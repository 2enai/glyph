import CommonCrypto
import CryptoKit
import Foundation

/// The language of the soundcore Work recorder (D3200, sold in China as 安克 AI 录音豆): frames over
/// Bluetooth LE, a session key, and Opus audio encrypted with a key per recording.
///
/// Worked out by others for use with hardware you own, see ThirdPartyNotices.md. Everything here is
/// plain data in, plain data out; the radio is in `BeanLink`.
public enum Bean {
    public static let service = "020CF5DA-0000-1000-8000-00805F9B34FB"
    public static let writer = "00007777-0000-1000-8000-00805F9B34FB"
    public static let reader = "00008888-0000-1000-8000-00805F9B34FB"

    public enum Failure: Error { case malformed, wrongKey }

    // MARK: Frames

    public struct Frame: Equatable, Sendable {
        public var type: UInt8, id: UInt8
        public var isOK: Bool
        public var body: [UInt8]

        public func number(at offset: Int) -> UInt32? {
            guard offset + 4 <= body.count else { return nil }
            return (0..<4).reduce(0) { $0 | UInt32(body[offset + $1]) << (8 * $1) }
        }
    }

    static func little(_ n: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) } }

    /// 08 EE 00 00 00 | type | id | length | body | checksum
    static func command(_ type: UInt8, _ id: UInt8, _ body: [UInt8] = []) -> Data {
        let bytes = [0x08, 0xEE, 0, 0, 0, type, id] + little(UInt32(body.count + 10)).prefix(2) + body
        return Data(bytes + [bytes.reduce(0, &+)])
    }

    static let askInfo = command(0x01, 0x01)
    /// Firmware 5 answers this only to its owner.
    static let askRecordings = command(0x1B, 0x0E, [0, 0])
    public static let stopRecording = command(0x18, 0x82, [0])
    /// Send what is being recorded as it is spoken, from now on.
    static let release = command(0x0B, 0x87, [0])
    /// Send a finished recording from its beginning.
    static func fetch(_ recording: UInt32) -> Data { command(0x1A, 0x07, little(0) + little(recording) + [0]) }
    static func listen(to recording: UInt32) -> Data { command(0x1A, 0x07, little(0) + little(recording) + [1]) }

    /// Notifications cut and join frames as they like.
    public struct Assembler {
        private var buffer: [UInt8] = []
        public init() {}

        public mutating func add(_ data: Data) -> [Frame] {
            buffer += data
            var frames: [Frame] = [], at = 0
            while buffer.count - at >= 10 {
                let length = Int(buffer[at + 7]) | Int(buffer[at + 8]) << 8
                guard buffer[at..<at + 4].elementsEqual([0x09, 0xFF, 0, 0]), (10...8192).contains(length) else { at += 1; continue }
                guard buffer.count - at >= length else { break }
                let bytes = buffer[at..<at + length]
                guard bytes.dropLast().reduce(0, &+) == bytes.last else { at += 1; continue }
                frames.append(Frame(type: bytes[at + 5], id: bytes[at + 6], isOK: bytes[at + 4] & 0x0F == 1, body: Array(bytes[(at + 9)..<(at + length - 1)])))
                at += length
            }
            buffer.removeFirst(at)
            return frames
        }
    }

    // MARK: What it says about itself

    public struct Info: Equatable, Sendable {
        public var firmware: String
        /// Tells one recorder from the next. The address that Bluetooth shows changes.
        public var serial: String
        /// In steps of ten.
        public var battery: Int
        public var isRecording: Bool

        public init(firmware: String, serial: String, battery: Int, isRecording: Bool) {
            (self.firmware, self.serial, self.battery, self.isRecording) = (firmware, serial, battery, isRecording)
        }

        init?(_ frame: Frame) {
            guard frame.type == 0x01, frame.id == 0x01, frame.body.count > 50 else { return nil }
            firmware = String(decoding: frame.body[3..<8], as: UTF8.self).trimmingCharacters(in: .controlCharacters)
            serial = String(decoding: frame.body[8..<24], as: UTF8.self).trimmingCharacters(in: .controlCharacters)
            battery = frame.body[1] <= 9 ? (Int(frame.body[1]) + 1) * 10 : min(100, Int(frame.body[1]))
            isRecording = frame.body[50] == 1
        }
    }

    /// Whether an account owns it, from its advertisement. Nil when that does not say.
    public static func isOwned(manufacturerData: Data?) -> Bool? {
        guard let manufacturerData, manufacturerData.count >= 7 else { return nil }
        return manufacturerData[manufacturerData.startIndex + 6] & 0x80 != 0
    }

    // MARK: Keys

    /// Both sides make a key pair and arrive at the same secret. The recorder sends its copy along.
    public struct Handshake {
        private let mine = P256.KeyAgreement.PrivateKey()
        var publicKey: [UInt8] { Array(mine.publicKey.x963Representation) }
        public init() {}

        public var request: Data { command(0x2E, 0x01, publicKey) }
        public func sessionKey(from frame: Frame) throws -> Data {
            guard frame.body.count == 97 else { throw Failure.malformed }
            return try key(theirs: frame.body[..<65], copy: frame.body[65...])
        }

        func key(theirs: ArraySlice<UInt8>, copy: ArraySlice<UInt8>) throws -> Data {
            let secret = try mine.sharedSecretFromKeyAgreement(with: .init(x963Representation: Data(theirs)))
            guard secret.withUnsafeBytes({ $0.elementsEqual(copy) }) else { throw Failure.wrongKey }
            return secret.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: Data([1, 2, 3]), sharedInfo: Data([1, 2, 3]), outputByteCount: 32
            ).withUnsafeBytes { Data($0) }
        }
    }

    /// Firmware 5 talks only to its owner. This is what makes a Mac the owner.
    public struct Ownership: Codable, Equatable, Sendable {
        public var account: String
        public var key: Data
        /// The recorder wants every proof to be newer than the last.
        public var lastProof: UInt32

        public mutating func proof(now: Date = Date()) throws -> Data {
            lastProof = max(UInt32(now.timeIntervalSince1970), lastProof + 1)
            let nonce = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            let sealed = try cipher(Data(Array(account.utf8) + little(lastProof)), key: key, iv: nonce)
            return command(0x0B, 0x8B, [UInt8(sealed.count)] + sealed + [UInt8(nonce.count)] + nonce)
        }
    }

    /// Asks a recorder without an owner to take this Mac. Somebody has to press its button to agree.
    public struct Claim {
        private let handshake = Handshake()
        private let account = (0..<20).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        private let time: UInt32
        public init(now: Date = Date()) { time = UInt32(now.timeIntervalSince1970) }

        public var request: Data {
            command(0x0B, 0x87, [1, UInt8(account.utf8.count)] + account.utf8 + little(time) + [65] + handshake.publicKey)
        }
        public func ownership(from frame: Frame) throws -> Ownership {
            let b = frame.body
            guard b.count == 100, b[0] == 1, b[1] == 65, b[67] == 32 else { throw Failure.malformed }
            return Ownership(account: account, key: try handshake.key(theirs: b[2..<67], copy: b[68...]), lastProof: time)
        }
    }

    /// AES-256-CTR, which is the same in both directions.
    static func cipher(_ data: Data, key: Data, iv: Data) throws -> Data {
        guard key.count == kCCKeySizeAES256, iv.count == kCCBlockSizeAES128 else { throw Failure.malformed }
        var cryptor: CCCryptorRef?
        let made = key.withUnsafeBytes { key in
            iv.withUnsafeBytes { iv in
                CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding),
                    iv.baseAddress, key.baseAddress, key.count, nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
            }
        }
        guard made == kCCSuccess, let cryptor else { throw Failure.malformed }
        defer { CCCryptorRelease(cryptor) }
        var out = Data(count: data.count), count = 0
        let done = out.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { CCCryptorUpdate(cryptor, $0.baseAddress, $0.count, out.baseAddress, out.count, &count) }
        }
        guard done == kCCSuccess, count == data.count else { throw Failure.malformed }
        return out
    }

    // MARK: Sound

    /// Opens the live sound of one recording: Opus packets of 20 ms, 48 kHz, mono.
    public struct Sound {
        static let magic = Data("soundcored3200".utf8)
        /// How each of its Opus packets begins: 20 ms, mono.
        static let opusMark: UInt8 = 0xBC
        public let recording: UInt32
        /// Sound of now, not of a finished recording.
        public let isLive: Bool
        private let key: Data, nonce: Data
        private var last: UInt32?
        /// Where in the recording the first packet was. What came before was not sent.
        public private(set) var firstPacket: UInt32?
        /// Packets that never arrived.
        public private(set) var missing = 0

        public init(head frame: Frame, sessionKey: Data) throws {
            let b = frame.body
            guard b.count >= 87, let recording = frame.number(at: 0), b[86] == 0 else { throw Failure.malformed }
            let opened = try cipher(Data(b[24..<70]), key: sessionKey, iv: Data(b[70..<86]))
            guard opened.starts(with: Self.magic) else { throw Failure.wrongKey }
            self.recording = recording
            isLive = frame.number(at: 4) == .max
            key = opened.dropFirst(Self.magic.count)
            nonce = Data(b[8..<20])
        }

        /// Units of 166 bytes: number, flags, 160 bytes of sound, padding that the last one may lack.
        /// With `isMixed` another recording is on its way too. Nothing but the key tells them apart.
        public mutating func packets(in frame: Frame, isMixed: Bool = false) throws -> [Data] {
            guard !frame.body.isEmpty, [0, 165].contains(frame.body.count % 166) else { throw Failure.malformed }
            var packets: [Data] = []
            for start in stride(from: 0, to: frame.body.count, by: 166) {
                let number = frame.number(at: start)!
                let iv = nonce + Data(little(number &* 10).reversed())
                let sound = try cipher(Data(frame.body[(start + 5)..<(start + 165)]), key: key, iv: iv)
                if isMixed, sound.first != Self.opusMark { continue }
                if let last {
                    guard number > last else { continue }
                    // A long gap is a jump in the numbering, not that much silence.
                    let lost = Int(number - last) - 1
                    missing += lost
                    if lost <= 50 { packets += Array(repeating: Data(), count: lost) }
                }
                if firstPacket == nil { firstPacket = number }
                last = number
                packets.append(sound.prefix(1 + (sound.lastIndex { $0 != 0 } ?? 0)))
            }
            return packets
        }
    }
}
