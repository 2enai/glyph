import AppKit
import ApplicationServices
import Carbon.HIToolbox
import GlyphCore

/// Puts text where the cursor is, or on the clipboard when there is no cursor.
@MainActor
enum TextInserter {
    enum Outcome: Equatable { case inserted, copied }
    /// What was on the clipboard before the last text, until it is back.
    private static var borrowed: (items: [NSPasteboardItem], change: Int)?
    /// No app may hold up Glyph for longer than this. Set here, it is the limit for all of them.
    private static let system: AXUIElement = {
        let all = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(all, 0.4)
        return all
    }()
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// The text field of Glyph itself that is being typed in. It needs no synthetic key presses.
    static var ownEditor: NSTextView? {
        guard NSApp.isActive, let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable else { return nil }
        return editor
    }

    static func deliver(_ text: String) async -> Outcome {
        if let editor = ownEditor {
            editor.insertText(text, replacementRange: editor.selectedRange())
            return .inserted
        }
        let trusted = AXIsProcessTrusted()
        let delivery: Delivery = trusted && !IsSecureEventInputEnabled() ? await currentDelivery() : .copyOnly

        let board = NSPasteboard.general
        guard delivery != .copyOnly else {
            board.emptyForThisMac()
            board.setString(text, forType: .string)
            return .copied
        }

        if delivery == .insertAndKeepCopy { return await pasteAndWatch(text, on: board) }

        // Without standing permission, reading the old clipboard would pop up a system alert
        // in the middle of a dictation. Then it is simply replaced.
        guard board.accessBehavior == .alwaysAllow else {
            board.emptyForThisMac()
            board.setString(text, forType: .string)
            board.setData(Data(), forType: transient)
            pressPaste()
            return .inserted
        }
        lend(text, on: board)
        pressPaste()
        return .inserted
    }

    /// The text is there, and what was there before is still to come back.
    static func isLending(on board: NSPasteboard = .general) -> Bool { borrowed?.change == board.changeCount }

    /// Puts the text on the clipboard until the app has taken it, then what was there before.
    /// A busy app takes it late, and must not get the old content instead.
    static func lend(_ text: String, on board: NSPasteboard) {
        let old = borrowed.flatMap { $0.change == board.changeCount ? $0.items : nil } ?? snapshot(board)
        let promise = TextPromise(text)
        board.emptyForThisMac()
        board.writeObjects([promise.item(marked: transient)])
        let ours = board.changeCount
        borrowed = (old, ours)
        Task {
            // Some apps read it more than once.
            try? await Task.sleep(for: .milliseconds(700))
            if !promise.wasTaken {
                for _ in 0..<100 where !promise.wasTaken && board.changeCount == ours { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard board.changeCount == ours else { return }
            borrowed = nil
            // A copied password was probably not meant for other devices in the first place.
            let isSecret = old.contains { $0.types.contains(concealed) }
            if !promise.wasTaken || isSecret { board.emptyForThisMac() } else { board.clearContents() }
            // Nobody took it. A promise is gone when Glyph quits, so leave the text itself.
            if !promise.wasTaken { board.setString(text, forType: .string) } else if !old.isEmpty { board.writeObjects(old) }
        }
    }

    /// For apps that do not say whether there is a text field. The text is only promised to the
    /// clipboard, so we notice when the app takes it. If nobody does, there was nowhere to type.
    private static func pasteAndWatch(_ text: String, on board: NSPasteboard) async -> Outcome {
        let promise = TextPromise(text)
        board.emptyForThisMac()
        board.writeObjects([promise.item(marked: transient)])
        let ours = board.changeCount
        pressPaste()
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(10))
            if promise.wasTaken { return .inserted }
        }
        // A promise is gone when Glyph quits. Leave the text itself.
        if board.changeCount == ours {
            board.emptyForThisMac()
            board.setString(text, forType: .string)
        }
        return .copied
    }

    /// Wakes up accessibility in the frontmost app while the user is still talking, so the
    /// focus check at the end gets an answer.
    static func prepare() {
        guard AXIsProcessTrusted(), let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        Task { await wake(pid) }
    }

    /// Electron apps such as VS Code and Slack keep accessibility off until somebody asks for their
    /// role. Old ones have to be told, which also puts them into screen reader mode until they quit.
    private static func wake(_ pid: pid_t) async {
        let app = AXUIElementCreateApplication(pid)
        for _ in 0..<10 {
            let focus = focusedElement(pid: pid)
            if focus.element != nil || focus.isBusy { return }
            _ = attribute(app, kAXRoleAttribute)
            try? await Task.sleep(for: .milliseconds(100))
        }
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    static func currentDelivery() async -> Delivery {
        let app = NSWorkspace.shared.frontmostApplication
        var focus = focusedElement(pid: app?.processIdentifier)
        if focus.element == nil, !focus.isBusy, let pid = app?.processIdentifier {
            // Somebody changed to another app while talking.
            _ = attribute(AXUIElementCreateApplication(pid), kAXRoleAttribute)
            try? await Task.sleep(for: .milliseconds(120))
            focus = focusedElement(pid: pid)
        }
        return FocusPolicy.decide(
            focus: focus.element.map(describe), bundleID: app?.bundleIdentifier, hasFocusedWindow: focus.hasWindow)
    }

    private static func focusedElement(pid: pid_t?) -> (element: AXUIElement?, hasWindow: Bool, isBusy: Bool) {
        guard let pid else { return (nil, false, false) }
        _ = system
        let app = AXUIElementCreateApplication(pid)
        let asked = Date()
        var element = attribute(app, kAXFocusedUIElementAttribute)
        // It hangs. Every further question would take as long.
        if element == nil, Date().timeIntervalSince(asked) > 0.35 { return (nil, true, true) }
        element = element ?? attribute(system, kAXFocusedUIElementAttribute)
        return (element.map { $0 as! AXUIElement }, attribute(app, kAXFocusedWindowAttribute) != nil, false)
    }

    private static func describe(_ element: AXUIElement) -> FocusSnapshot {
        FocusSnapshot(
            role: attribute(element, kAXRoleAttribute) as? String,
            subrole: attribute(element, kAXSubroleAttribute) as? String,
            isValueSettable: isSettable(element, kAXValueAttribute),
            isSelectedTextSettable: isSettable(element, kAXSelectedTextAttribute),
            hasSelectedTextRange: attribute(element, kAXSelectedTextRangeAttribute) != nil,
            isEnabled: (attribute(element, kAXEnabledAttribute) as? Bool) ?? true)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private static func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
    }

    private static func pressPaste() {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
            event?.flags = .maskCommand
            event?.setIntegerValueField(.eventSourceUserData, value: KeyTrigger.own)
            event?.post(tap: .cgSessionEventTap)
        }
    }

    static func snapshot(_ board: NSPasteboard) -> [NSPasteboardItem] {
        (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
    }
}

private extension NSPasteboard {
    /// What is put on it next is not offered to the phone or to another Mac nearby.
    func emptyForThisMac() { prepareForNewContents(with: .currentHostOnly) }
}

private final class TextPromise: NSObject, NSPasteboardItemDataProvider {
    private let text: String
    private(set) var wasTaken = false
    init(_ text: String) { self.text = text }

    /// Clipboard managers read everything new within milliseconds, unless it is marked.
    func item(marked mark: NSPasteboard.PasteboardType) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setDataProvider(self, forTypes: [.string])
        item.setData(Data(), forType: mark)
        return item
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        wasTaken = true
        item.setString(text, forType: type)
    }
}
