import Foundation

/// Turns raw modifier-key events into dictation commands.
///
/// Idle: tap the key twice quickly to start. Keep the second press held to use it as
/// push-to-talk (release finishes).
/// Recording: one clean tap finishes.
///
/// A tap only counts when nothing else happens while the key is down, so Ctrl+C,
/// Ctrl+click and friends never trigger anything.
public struct TapDetector: Sendable {
    public enum Input: Sendable, Equatable {
        case down          // the trigger modifier went down, alone
        case up            // the trigger modifier was released
        case interference  // any other key, modifier or mouse button
    }

    public enum Action: Sendable, Equatable { case start, finish, cancel }

    /// Longest press that still counts as a tap.
    public var maxTapDuration: TimeInterval = 0.35
    /// The same while recording. There is nothing to mix it up with, and nobody should have to press twice.
    public var maxFinishDuration: TimeInterval = 0.8
    /// Longest pause between the two taps.
    public var maxGap: TimeInterval = 0.35
    /// Holding the second press at least this long turns it into push-to-talk.
    public var holdThreshold: TimeInterval = 0.5
    /// After finishing, ignore the key briefly so a double tap to stop does not restart.
    public var cooldown: TimeInterval = 0.6

    private var downAt: TimeInterval?
    private var pressIsClean = false
    private var lastTapAt: TimeInterval?
    private var startedByThisPress = false
    private var ignoreUntil: TimeInterval = -.infinity

    public init() {}

    public mutating func handle(_ input: Input, at time: TimeInterval, isRecording: Bool) -> Action? {
        switch input {
        case .down:
            guard time >= ignoreUntil else { return nil }
            downAt = time
            pressIsClean = true
            if !isRecording, let last = lastTapAt, time - last <= maxGap {
                lastTapAt = nil
                startedByThisPress = true
                return .start
            }
            lastTapAt = nil
            startedByThisPress = false
            return nil

        case .up:
            guard let down = downAt else { return nil }
            let held = time - down
            let clean = pressIsClean
            let started = startedByThisPress
            downAt = nil
            startedByThisPress = false

            if started {
                guard clean, held >= holdThreshold, isRecording else { return nil }
                ignoreUntil = time + cooldown
                return .finish
            }
            guard clean, held <= (isRecording ? maxFinishDuration : maxTapDuration) else { return nil }
            if isRecording {
                ignoreUntil = time + cooldown
                return .finish
            }
            lastTapAt = time
            return nil

        case .interference:
            lastTapAt = nil
            guard let downAt else { return nil }
            // Push-to-talk by now. Touching a key must not throw away what was said.
            if startedByThisPress, isRecording, time - downAt >= holdThreshold { return nil }
            let wasClean = pressIsClean
            pressIsClean = false
            // Ctrl, Ctrl+C: the second press was the start of a shortcut, not a trigger.
            return startedByThisPress && wasClean && isRecording ? .cancel : nil
        }
    }
}
