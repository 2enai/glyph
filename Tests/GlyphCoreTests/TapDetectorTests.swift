import Testing
@testable import GlyphCore

/// Feeds events and tracks the recording state the way the app does.
private struct Rig {
    var detector = TapDetector()
    var recording = false
    var log: [TapDetector.Action] = []

    init(oneTap: Bool = false) { detector.startsWithOneTap = oneTap }

    mutating func send(_ input: TapDetector.Input, _ time: Double) {
        guard let action = detector.handle(input, at: time, isRecording: recording) else { return }
        log.append(action)
        recording = action == .start
    }
    mutating func tap(_ time: Double, hold: Double = 0.08) { send(.down, time); send(.up, time + hold) }
}

@Suite struct TapDetectorTests {
    @Test func doubleTapStarts() {
        var r = Rig(); r.tap(0); r.tap(0.2)
        #expect(r.log == [.start])
    }
    @Test func singleTapDoesNothing() {
        var r = Rig(); r.tap(0); r.tap(2)
        #expect(r.log.isEmpty)
    }
    @Test func singleTapFinishes() {
        var r = Rig(); r.tap(0); r.tap(0.2); r.tap(5)
        #expect(r.log == [.start, .finish])
    }
    @Test func doubleTapToFinishDoesNotRestart() {
        var r = Rig(); r.tap(0); r.tap(0.2); r.tap(5); r.tap(5.2)
        #expect(r.log == [.start, .finish])
    }
    @Test func canStartAgainAfterCooldown() {
        var r = Rig(); r.tap(0); r.tap(0.2); r.tap(5); r.tap(6); r.tap(6.2)
        #expect(r.log == [.start, .finish, .start])
    }
    @Test func holdSecondPressIsPushToTalk() {
        var r = Rig(); r.tap(0); r.send(.down, 0.2); r.send(.up, 3)
        #expect(r.log == [.start, .finish])
    }
    @Test func shortcutsNeverTrigger() {
        var r = Rig()
        for t in [0.0, 0.25, 0.5] { r.send(.down, t); r.send(.interference, t + 0.03); r.send(.up, t + 0.1) }
        #expect(r.log.isEmpty)
    }
    @Test func shortcutRightAfterATapIsCancelled() {
        var r = Rig(); r.tap(0); r.send(.down, 0.2); r.send(.interference, 0.25); r.send(.up, 0.3)
        #expect(r.log == [.start, .takeBack])
    }
    @Test func typingBetweenTapsResets() {
        var r = Rig(); r.tap(0); r.send(.interference, 0.15); r.tap(0.25)
        #expect(r.log.isEmpty)
    }
    @Test func shortcutWhileRecordingKeepsRecording() {
        var r = Rig(); r.tap(0); r.tap(0.2)
        r.send(.down, 3); r.send(.interference, 3.05); r.send(.up, 3.1)
        #expect(r.log == [.start])
    }
    @Test func longPressIsNotATap() {
        var r = Rig(); r.tap(0, hold: 0.8); r.tap(1.0)
        #expect(r.log.isEmpty)
    }
    @Test func aSlowPressFinishesToo() {
        var r = Rig(); r.tap(0); r.tap(0.2); r.tap(5, hold: 0.6)
        #expect(r.log == [.start, .finish])
        r = Rig(); r.tap(0); r.tap(0.2); r.tap(5, hold: 1.5)
        #expect(r.log == [.start])
    }
    @Test func oneTapStartsAndOneFinishes() {
        var r = Rig(oneTap: true); r.tap(0)
        #expect(r.log == [.start])
        r.tap(3); r.tap(5)
        #expect(r.log == [.start, .finish, .start])
    }
    @Test func twoTapsOutOfHabitStartOnce() {
        var r = Rig(oneTap: true); r.tap(0); r.tap(0.2); r.tap(3); r.tap(3.2)
        #expect(r.log == [.start, .finish])
    }
    @Test func holdingTheOnlyPressIsPushToTalk() {
        var r = Rig(oneTap: true); r.send(.down, 0); r.send(.held, 0.25)
        #expect(r.log == [.start])
        r.send(.up, 3)
        #expect(r.log == [.start, .finish])
        // A slow tap is a tap.
        r = Rig(oneTap: true); r.send(.down, 0); r.send(.held, 0.25); r.send(.up, 0.4)
        #expect(r.log == [.start])
        r.tap(4)
        #expect(r.log == [.start, .finish])
    }
    @Test func holdingAgainRightAfterLettingGo() {
        var r = Rig(oneTap: true); r.send(.down, 0); r.send(.held, 0.25); r.send(.up, 3)
        r.send(.down, 3.2); r.send(.held, 3.45); r.send(.up, 8)
        #expect(r.log == [.start, .finish, .start, .finish])
    }
    @Test func shortcutsWithTheOnlyPressDoNothing() {
        var r = Rig(oneTap: true)
        r.send(.down, 0); r.send(.interference, 0.1); r.send(.held, 0.25); r.send(.interference, 0.6); r.send(.up, 1)
        #expect(r.log.isEmpty)
        // Slow ones are taken back, unless somebody has been talking for a while.
        r.send(.down, 2); r.send(.held, 2.25); r.send(.interference, 2.7); r.send(.up, 3)
        #expect(r.log == [.start, .takeBack])
        r = Rig(oneTap: true); r.send(.down, 0); r.send(.held, 0.25); r.send(.interference, 4); r.send(.up, 5)
        #expect(r.log == [.start, .finish])
    }
    @Test func aLateReminderIsForAnOlderPress() {
        var r = Rig(oneTap: true); r.send(.down, 0); r.send(.interference, 0.05); r.send(.up, 0.1)
        r.send(.down, 0.2); r.send(.held, 0.25)
        #expect(r.log.isEmpty)
        var twice = Rig(); twice.send(.down, 0); twice.send(.held, 0.25); twice.send(.up, 0.3)
        #expect(twice.log.isEmpty)
    }
    @Test func aRecordingThatEndsDuringThePressIsNotFollowedByAnother() {
        var r = Rig(oneTap: true); r.tap(0); r.send(.down, 9); r.recording = false; r.send(.held, 9.25); r.send(.up, 9.3)
        #expect(r.log == [.start])
    }
    @Test func touchingAKeyWhileHoldingKeepsRecording() {
        var r = Rig(); r.tap(0); r.send(.down, 0.2); r.send(.interference, 20); r.send(.up, 25)
        #expect(r.log == [.start, .finish])
    }
}
