import Foundation
import Testing
@testable import GlyphCore

@Suite struct EarsTests {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    func zeros(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * 16_000)) }
    /// A quiet room, never quite silent.
    func room(_ seconds: Double) -> [Float] { (0..<Int(seconds * 16_000)).map { $0 % 2 == 0 ? 0.0003 : -0.0003 } }
    func voice(_ seconds: Double) -> [Float] { (0..<Int(seconds * 16_000)).map { sin(Float($0) * 0.1) * 0.1 } }

    @Test func leavesOutTheZerosBeforeTheFirstSound() {
        var ears = Ears(at: start)
        ears.open()
        ears.hear(zeros(0.5), at: start + 0.5)
        #expect(ears.samples.isEmpty && ears.isSilent && ears.brought == 8_000)
        #expect(!ears.isListening(after: 0.5) && ears.isListening(after: 2.1))
        ears.hear(room(0.1), at: start + 0.6)
        #expect(ears.samples.count == 1_600 && !ears.isSilent && ears.isListening(after: 0.6))
    }

    @Test func aWorkingMicrophoneIsNeverReplaced() {
        var ears = Ears(at: start)
        ears.open()
        ears.hear(room(3), at: start + 3)
        ears.hearAside(voice(3))
        #expect(!ears.needsStandIn(at: start + 30) && ears.aside.isEmpty)
        let used = ears.close()
        #expect(!used && ears.samples.count == 48_000)
    }

    @Test func aHeadsetThatStartsLateIsKept() {
        var ears = Ears(at: start)
        ears.open()
        ears.hear(zeros(1.5), at: start + 1.5)
        ears.hearAside(room(0.5) + voice(1))
        #expect(!ears.needsStandIn(at: start + 1.5))
        ears.hear(voice(0.5), at: start + 2)
        #expect(!ears.needsStandIn(at: start + 9) && ears.samples.count == 8_000 && ears.aside.isEmpty)
    }

    @Test(arguments: [true, false]) func aSilentOneIsReplacedWhenSomebodyTalks(isExpected: Bool) {
        var ears = Ears(at: start)
        ears.open(expectingSilence: isExpected)
        ears.hear(zeros(1), at: start + 1)
        ears.hearAside(room(3))
        #expect(!ears.needsStandIn(at: start + 30), "nobody talks")
        #expect(ears.isListening(after: 0.3) == isExpected)
        ears.hearAside(voice(0.5))
        #expect(ears.needsStandIn(at: start + 1) == isExpected && ears.needsStandIn(at: start + 2))
        ears.standIn()
        ears.hear(voice(1), at: start + 4)
        #expect(ears.samples == room(3) + voice(0.5) + voice(1) && !ears.isSilent)
    }

    @Test func oneThatBringsNothingAtAllIsReplacedToo() {
        var ears = Ears(at: start)
        ears.open()
        ears.hearAside(room(1) + voice(1))
        #expect(ears.needsStandIn(at: start + 2))
    }

    @Test func aShortDictationIsNotLost() {
        var ears = Ears(at: start)
        ears.open()
        ears.hearAside(voice(0.6))
        var used = ears.close()
        #expect(used && ears.samples == voice(0.6))
        ears = Ears(at: start)
        ears.open()
        used = ears.close()
        #expect(!used && ears.samples.isEmpty)
    }

    @Test func pausesStayAndSwitchingOffMidwayIsNoticed() {
        var ears = Ears(at: start)
        ears.open()
        ears.hear(voice(1), at: start + 1)
        ears.hear(zeros(0.9), at: start + 1.9)
        #expect(ears.samples.count == 30_400 && !ears.isSilent)
        ears.hear(zeros(0.2), at: start + 2.1)
        #expect(ears.isSilent && ears.samples.count == 30_400)
        ears.hearAside(room(1))
        let used = ears.close()
        #expect(!used, "nobody talked after that")
        ears.hearAside(voice(1))
        #expect(ears.needsStandIn(at: start + 4.1))
        ears.standIn()
        #expect(ears.samples == voice(1) + zeros(0.9) + room(1) + voice(1))
    }

    @Test func steadyNoiseIsNobodyTalking() {
        #expect(!Ears.isTalking(voice(5)) && !Ears.isTalking(room(5)) && !Ears.isTalking([]))
        #expect(!Ears.isTalking(room(2) + voice(0.05) + room(1)), "a click")
        #expect(Ears.isTalking(room(2) + voice(0.4)))
    }

    @Test func aLongWaitDoesNotPileUp() {
        var ears = Ears(at: start)
        ears.open()
        for _ in 0..<200 { ears.hearAside(room(1)) }
        #expect(ears.aside.count <= 60 * 16_000 && ears.aside.count >= 30 * 16_000)
    }
}
