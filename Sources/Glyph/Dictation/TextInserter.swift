import AppKit
import ApplicationServices
import Carbon.HIToolbox
import GlyphCore

/// Puts text where the cursor is, or on the clipboard when there is no cursor.
@MainActor
enum TextInserter {
    enum Outcome: Equatable { case inserted, copied }
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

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
            board.clearContents()
            board.setString(text, forType: .string)
            return .copied
        }

        if delivery == .insertAndKeepCopy { return await pasteAndWatch(text, on: board) }

        // Without standing permission, reading the old clipboard would pop up a system alert
        // in the middle of a dictation. Then it is simply replaced.
        let mayRead = board.accessBehavior == .alwaysAllow
        let saved = mayRead ? snapshot(board) : nil
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if saved != nil {
            // Tells clipboard managers this one is just passing through.
            item.setData(Data(), forType: transient)
        }
        board.writeObjects([item])
        let ours = board.changeCount
        pressPaste()

        guard let saved else { return .inserted }
        Task {
            // The target app reads the clipboard a moment after the key press.
            try? await Task.sleep(for: .milliseconds(700))
            guard board.changeCount == ours else { return }
            board.clearContents()
            if !saved.isEmpty { board.writeObjects(saved) }
        }
        return .inserted
    }

    /// For apps that do not say whether there is a text field. The text is only promised to the
    /// clipboard, so we notice when the app takes it. If nobody does, there was nowhere to type.
    private static func pasteAndWatch(_ text: String, on board: NSPasteboard) async -> Outcome {
        let promise = TextPromise(text)
        let item = NSPasteboardItem()
        item.setDataProvider(promise, forTypes: [.string])
        // Clipboard managers read everything new within milliseconds, unless it is marked like this.
        item.setData(Data(), forType: transient)
        board.clearContents()
        board.writeObjects([item])
        let ours = board.changeCount
        pressPaste()
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(10))
            if promise.wasTaken { return .inserted }
        }
        // A promise is gone when Glyph quits. Leave the text itself.
        if board.changeCount == ours {
            board.clearContents()
            board.setString(text, forType: .string)
        }
        return .copied
    }

    /// Wakes up accessibility in the frontmost app while the user is still talking, so the
    /// focus check at the end gets an answer.
    static func prepare() {
        guard AXIsProcessTrusted() else { return }
        Task { _ = await currentDelivery() }
    }

    static func currentDelivery() async -> Delivery {
        let app = NSWorkspace.shared.frontmostApplication
        var focus = focusedElement(pid: app?.processIdentifier)
        if focus.element == nil, let pid = app?.processIdentifier {
            // Electron apps keep accessibility off until a client asks for it.
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
            try? await Task.sleep(for: .milliseconds(120))
            focus = focusedElement(pid: pid)
        }
        return FocusPolicy.decide(
            focus: focus.element.map(describe), bundleID: app?.bundleIdentifier, hasFocusedWindow: focus.hasWindow)
    }

    private static func focusedElement(pid: pid_t?) -> (element: AXUIElement?, hasWindow: Bool) {
        guard let pid else { return (nil, false) }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        let element = attribute(app, kAXFocusedUIElementAttribute)
            ?? attribute(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)
        return (element.map { $0 as! AXUIElement }, attribute(app, kAXFocusedWindowAttribute) != nil)
    }

    private static func describe(_ element: AXUIElement) -> FocusSnapshot {
        AXUIElementSetMessagingTimeout(element, 0.4)
        return FocusSnapshot(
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

private final class TextPromise: NSObject, NSPasteboardItemDataProvider {
    private let text: String
    private(set) var wasTaken = false
    init(_ text: String) { self.text = text }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        wasTaken = true
        item.setString(text, forType: type)
    }
}
