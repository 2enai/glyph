import AVFoundation
import CryptoKit
import Foundation
import Testing
@testable import GlyphCore

/// Plays the recorder: answers like firmware 4 or 5 as the protocol notes describe them.
private final class FakeBean {
    var owner: Bean.Ownership?
    let needsOwner: Bool
    var received: [(type: UInt8, id: UInt8, body: [UInt8])] = []
    var outbox: [Data] = []
    private let pair = P256.KeyAgreement.PrivateKey()
    private var session = Data()
    private let fileKey = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    private let nonce = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
    private var claim: [UInt8] = []

    init(needsOwner: Bool, owner: Bean.Ownership? = nil) { (self.needsOwner, self.owner) = (needsOwner, owner) }

    static func frame(_ type: UInt8, _ id: UInt8, _ body: [UInt8]) -> Data {
        let bytes = [0x09, 0xFF, 0, 0, 1, type, id] + Bean.little(UInt32(body.count + 10)).prefix(2) + body
        return Data(bytes + [bytes.reduce(0, &+)])
    }
    func say(_ type: UInt8, _ id: UInt8, _ body: [UInt8]) { outbox.append(Self.frame(type, id, body)) }

    private func agree(_ theirs: [UInt8]) throws -> (secret: [UInt8], key: Data) {
        let secret = try pair.sharedSecretFromKeyAgreement(with: .init(x963Representation: Data(theirs)))
        let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data([1, 2, 3]), sharedInfo: Data([1, 2, 3]), outputByteCount: 32)
        return (secret.withUnsafeBytes { Array($0) }, key.withUnsafeBytes { Data($0) })
    }

    func hear(_ data: Data) throws {
        let b = [UInt8](data)
        #expect(b.starts(with: [0x08, 0xEE, 0, 0, 0]) && Int(b[7]) | Int(b[8]) << 8 == b.count && b.dropLast().reduce(0, &+) == b.last)
        let body = Array(b[9..<(b.count - 1)])
        received.append((b[5], b[6], body))
        switch (b[5], b[6]) {
        case (0x01, 0x01):
            var info = [UInt8](repeating: 0, count: 56)
            info[1] = 7
            info.replaceSubrange(3..<8, with: Array((needsOwner ? "05.00" : "04.92").utf8))
            info.replaceSubrange(8..<24, with: Array("007f1d04cca30001".utf8))
            say(0x01, 0x01, info)
        case (0x2E, 0x01):
            let (secret, key) = try agree(body)
            session = key
            say(0x2E, 0x01, Array(pair.publicKey.x963Representation) + secret)
        case (0x1B, 0x0E):
            say(0x1B, 0x0E, needsOwner ? [0xFF] : [UInt8](repeating: 0, count: 10))
        case (0x0B, 0x8B):
            guard let owner else { return say(0x0B, 0x8B, [0xFD]) }
            let length = Int(body[0]), plain = try [UInt8](Bean.cipher(Data(body[1...length]), key: owner.key, iv: Data(body[(length + 2)...])))
            let time = plain.suffix(4).enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * $1.offset) }
            let isRight = plain.dropLast(4).elementsEqual(owner.account.utf8) && time > owner.lastProof
            if isRight { self.owner?.lastProof = time }
            say(0x0B, 0x8B, [isRight ? 0 : 0xFF])
        case (0x0B, 0x87):
            if body == [0] { owner = nil }
            claim = body
            say(0x0B, 0x87, [])
        case (0x1A, 0x07):
            let wrapped = try Bean.cipher(Data("soundcored3200".utf8) + fileKey, key: session, iv: nonce)
            say(0x1A, 0x07, Array(body[4..<8]) + [255, 255, 255, 255] + nonce + wrapped + nonce + [0])
        default: break
        }
    }

    func pressToAgree() throws {
        let length = Int(claim[1]), time = claim[(2 + length)..<(6 + length)].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * $1.offset) }
        let (secret, key) = try agree(Array(claim[(7 + length)...]))
        owner = .init(account: String(decoding: claim[2..<(2 + length)], as: UTF8.self), key: key, lastProof: time)
        say(0x0B, 0x88, [1, 65] + pair.publicKey.x963Representation + [32] + secret)
    }

    func unit(_ number: UInt32, _ packet: Data) throws -> [UInt8] {
        let iv = nonce.prefix(12) + Data(Bean.little(number * 10).reversed())
        return try Bean.little(number) + [0] + Bean.cipher(packet + Data(count: 160 - packet.count), key: fileKey, iv: Data(iv)) + [0]
    }
}

@Suite struct BeanTests {
    /// Lets both sides talk until neither has anything to say. Notifications arrive in odd pieces.
    @discardableResult
    private func talk(_ mac: BeanConversation, _ bean: FakeBean) throws -> [BeanConversation.Event] {
        var events: [BeanConversation.Event] = []
        while !bean.outbox.isEmpty {
            let stream = bean.outbox.reduce(Data(), +)
            bean.outbox = []
            for start in stride(from: 0, to: stream.count, by: 47) {
                events += try mac.receive(stream.subdata(in: start..<min(start + 47, stream.count)))
            }
        }
        return events
    }
    private func connect(_ bean: FakeBean, _ ownership: Bean.Ownership? = nil) throws -> (BeanConversation, [BeanConversation.Event]) {
        let mac = BeanConversation(ownership: ownership) { data in #expect(throws: Never.self) { try bean.hear(data) } }
        mac.begin()
        return (mac, try talk(mac, bean))
    }

    @Test func olderFirmwareNeedsNoOwner() throws {
        let (_, events) = try connect(FakeBean(needsOwner: false))
        guard case .info(let info) = events.first else { Issue.record("no info"); return }
        #expect(info.firmware == "04.92" && info.battery == 80 && info.serial == "007f1d04cca30001" && !info.isRecording)
        #expect(events.last == .ready)
    }

    @Test func newerFirmwareWantsAnOwnerAndRemembersIt() throws {
        let bean = FakeBean(needsOwner: true)
        let (mac, events) = try connect(bean)
        #expect(events.last == .needsOwner)
        // Nothing asks it to change hands by itself.
        #expect(!bean.received.contains { $0.type == 0x0B })
        mac.claim()
        #expect(try talk(mac, bean) == [.waitsForButton])
        try bean.pressToAgree()
        #expect(try talk(mac, bean) == [.ready])
        var ownership = mac.ownership
        for _ in 0..<3 {
            let (again, events) = try connect(bean, ownership)
            #expect(events.last == .ready)
            ownership = again.ownership
        }
        let (last, _) = try connect(bean, ownership)
        last.release()
        #expect(try talk(last, bean) == [.released])
        #expect(last.ownership == nil && bean.owner == nil)
    }

    @Test func someoneElsesRecorderSaysNo() throws {
        let owner = Bean.Ownership(account: "a", key: Data(count: 32), lastProof: 0)
        let (_, events) = try connect(FakeBean(needsOwner: true, owner: owner), .init(account: "a", key: Data(repeating: 1, count: 32), lastProof: 0))
        #expect(events.last == .needsOwner)
    }

    @Test func pressingTheButtonBringsTheSound() throws {
        let bean = FakeBean(needsOwner: false)
        let (mac, _) = try connect(bean)
        let packets = (1...6).map { Data(repeating: UInt8($0), count: 100 + $0) }
        bean.say(0x1A, 0x06, Bean.little(1_766_480_000))
        #expect(try talk(mac, bean) == [.started])
        #expect(bean.received.last?.body == [0, 0, 0, 0] + Bean.little(1_766_480_000) + [1])
        // It starts in the middle, says 37 twice and loses 39.
        bean.say(0x1A, 0x08, try bean.unit(36, packets[0]) + bean.unit(37, packets[1]))
        bean.say(0x1A, 0x08, try bean.unit(37, packets[1]) + bean.unit(38, packets[2]).dropLast())
        bean.say(0x1A, 0x08, try bean.unit(40, packets[3]))
        #expect(try talk(mac, bean) == [.sound([packets[0], packets[1]]), .sound([packets[2]]), .sound([Data(), packets[3]])])
        #expect(mac.sound?.firstPacket == 36 && mac.sound?.missing == 1)
        bean.say(0x18, 0x82, [UInt8](repeating: 0, count: 10))
        bean.say(0x1A, 0x08, try bean.unit(41, packets[4]))
        bean.say(0x1A, 0x0A, [UInt8](repeating: 0, count: 9))
        #expect(try talk(mac, bean) == [.stopping, .sound([packets[4]]), .ended])
        // It never tells the recorder to stop or to delete anything.
        #expect(!bean.received.contains { $0.type == 0x18 || $0.id == 0x10 })
    }

    @Test func nobodyListensAfterCancelling() throws {
        let bean = FakeBean(needsOwner: false)
        let (mac, _) = try connect(bean)
        bean.say(0x1A, 0x06, Bean.little(7))
        try talk(mac, bean)
        mac.isListening = false
        bean.say(0x1A, 0x08, try bean.unit(1, Data([1, 2])))
        #expect(try talk(mac, bean).isEmpty)
        bean.say(0x18, 0x82, [0])
        bean.say(0x1A, 0x06, Bean.little(8))
        #expect(try talk(mac, bean) == [.stopping, .started])
        #expect(mac.isListening)
    }

    @Test func noiseBetweenFramesIsSkipped() {
        var assembler = Bean.Assembler()
        var broken = FakeBean.frame(1, 3, [5, 5])
        broken[9] = 6
        let frames = assembler.add(Data([1, 9, 255]) + broken + FakeBean.frame(1, 4, [1, 0]))
        #expect(frames.map(\.id) == [4])
    }

    @Test func advertisementTellsWhetherItHasAnOwner() {
        #expect(Bean.isOwned(manufacturerData: Data([1, 2, 3, 4, 5, 6, 0x91, 0])) == true)
        #expect(Bean.isOwned(manufacturerData: Data([1, 2, 3, 4, 5, 6, 0x11, 0])) == false)
        #expect(Bean.isOwned(manufacturerData: Data([1, 2])) == nil)
    }

    @Test func opusBecomesTheSameTone() throws {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 960,
            mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        let pcm = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let opus = try #require(AVAudioFormat(streamDescription: &description))
        let encoder = try #require(AVAudioConverter(from: pcm, to: opus))
        let tone = try #require(AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 48_000))
        tone.frameLength = 48_000
        for i in 0..<48_000 { tone.floatChannelData![0][i] = 0.5 * sin(2 * .pi * 440 * Float(i) / 48_000) }
        var packets: [Data] = [], isFed = false
        while packets.count < 200 {
            let out = AVAudioCompressedBuffer(format: encoder.outputFormat, packetCapacity: 1, maximumPacketSize: 1_500)
            let status = encoder.convert(to: out, error: nil) { _, status in
                status.pointee = isFed ? .endOfStream : .haveData
                defer { isFed = true }
                return isFed ? nil : tone
            }
            guard status == .haveData, out.byteLength > 0 else { break }
            packets.append(Data(bytes: out.data, count: Int(out.byteLength)))
        }
        #expect(packets.count >= 49)
        let reader = try #require(OpusReader())
        let samples = reader.samples(from: packets + [Data()])
        #expect(abs(samples.count - (packets.count + 1) * 320) < 400)
        let middle = samples[4_000..<12_000], crossings = zip(middle, middle.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        #expect((218...222).contains(crossings))
        #expect((0.4...0.6).contains(middle.max() ?? 0))
    }
}
