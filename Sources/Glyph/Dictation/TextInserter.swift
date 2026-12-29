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
    /// How the last text ended, and where that was.
    private static var last: (end: Character, app: pid_t, window: AXUIElement?, at: TimeInterval)?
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

    /// With `spacing`, Chinese and English are kept apart.
    static func deliver(_ text: String, spacing: Bool) async -> Outcome {
        if let editor = ownEditor {
            let range = editor.selectedRange(), all = editor.string as NSString
            let previous = range.location > 0 ? all.substring(with: all.rangeOfComposedCharacterSequence(at: range.location - 1)).first : nil
            editor.insertText(continuing(previous, with: text, spacing: spacing), replacementRange: range)
            return .inserted
        }
        let trusted = AXIsProcessTrusted()
        let (delivery, previous) = trusted && !IsSecureEventInputEnabled() ? await currentDelivery() : (.copyOnly, nil)
        let spaced = continuing(previous, with: text, spacing: spacing)

        let board = NSPasteboard.general
        guard delivery != .copyOnly else {
            last = nil
            board.keep(text)
            return .copied
        }

        if delivery == .insertAndKeepCopy {
            guard await pasteAndWatch(spaced, on: board) else {
                last = nil
                return .copied
            }
            remember(text)
            return .inserted
        }
        defer { remember(text) }

        // Without standing permission, reading the old clipboard would pop up a system alert
        // in the middle of a dictation. Then it is simply replaced.
        guard board.accessBehavior == .alwaysAllow else {
            board.emptyForThisMac()
            board.setString(spaced, forType: .string)
            board.setData(Data(), forType: transient)
            pressPaste()
            return .inserted
        }
        lend(spaced, on: board)
        pressPaste()
        return .inserted
    }

    /// The second sentence goes behind the first, and nobody says the space between them.
    private static func continuing(_ previous: Character?, with text: String, spacing: Bool) -> String {
        guard let previous, TextNormalizer.needsSpace(before: text, after: previous, spacing: spacing) else { return text }
        return " " + text
    }

    private static func remember(_ text: String) {
        guard let end = text.last, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return last = nil }
        last = (end, pid, window(of: pid), ProcessInfo.processInfo.systemUptime)
    }

    /// Browsers and terminals do not say where the cursor is. As long as nobody touches a key or the
    /// mouse, it is still behind the last text.
    private static func endOfLast(in pid: pid_t?) -> Character? {
        guard let last, last.app == pid, last.window == window(of: last.app) else { return nil }
        let since = ProcessInfo.processInfo.systemUptime - last.at
        let isUntouched = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].allSatisfy {
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) > since
        }
        return isUntouched ? last.end : nil
    }

    private static func window(of pid: pid_t) -> AXUIElement? {
        attribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute).map { $0 as! AXUIElement }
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
    private static func pasteAndWatch(_ text: String, on board: NSPasteboard) async -> Bool {
        let promise = TextPromise(text)
        board.emptyForThisMac()
        board.writeObjects([promise.item(marked: transient)])
        let ours = board.changeCount
        pressPaste()
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(10))
            if promise.wasTaken { return true }
        }
        // A promise is gone when Glyph quits. Leave the text itself.
        if board.changeCount == ours { board.keep(text.trimmingCharacters(in: .whitespaces)) }
        return false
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

    /// What to do with the text, and the character it goes behind if the app says.
    static func currentDelivery() async -> (Delivery, previous: Character?) {
        let app = NSWorkspace.shared.frontmostApplication
        var focus = focusedElement(pid: app?.processIdentifier)
        if focus.element == nil, !focus.isBusy, let pid = app?.processIdentifier {
            // Somebody changed to another app while talking.
            _ = attribute(AXUIElementCreateApplication(pid), kAXRoleAttribute)
            try? await Task.sleep(for: .milliseconds(120))
            focus = focusedElement(pid: pid)
        }
        let delivery = FocusPolicy.decide(
            focus: focus.element.map(describe), bundleID: app?.bundleIdentifier, hasFocusedWindow: focus.hasWindow)
        // In a terminal the cursor of the text view is not where the text goes.
        let isKnown = delivery == .insert && !FocusPolicy.alwaysTextApps.contains(app?.bundleIdentifier ?? "")
        return (delivery, (isKnown ? focus.element.flatMap(characterBeforeCursor) : nil) ?? endOfLast(in: app?.processIdentifier))
    }

    /// Nothing at the start of a paragraph.
    static func characterBeforeCursor(in element: AXUIElement) -> Character? {
        var range = CFRange(), found: CFTypeRef?
        func ask(_ question: String, _ about: CFTypeRef) -> CFTypeRef? {
            AXUIElementCopyParameterizedAttributeValue(element, question as CFString, about, &found) == .success ? found : nil
        }
        // A web page. Counting characters there leads into the paragraph above, or into the gray hint
        // of an empty editor.
        if let selection = attribute(element, "AXSelectedTextMarkerRange") {
            guard CFGetTypeID(selection) == AXTextMarkerRangeGetTypeID() else { return nil }
            let cursor = AXTextMarkerRangeCopyStartMarker(selection as! AXTextMarkerRange)
            guard let paragraph = ask("AXParagraphTextMarkerRangeForTextMarker", cursor),
                  CFGetTypeID(paragraph) == AXTextMarkerRangeGetTypeID() else { return nil }
            let before = AXTextMarkerRangeCreate(nil, AXTextMarkerRangeCopyStartMarker(paragraph as! AXTextMarkerRange), cursor)
            return (ask("AXStringForTextMarkerRange", before) as? String)?.last
        }
        guard let selection = attribute(element, kAXSelectedTextRangeAttribute), CFGetTypeID(selection) == AXValueGetTypeID(),
              AXValueGetValue(selection as! AXValue, .cfRange, &range), range.location > 0 else { return nil }
        range = CFRange(location: range.location - 1, length: 1)
        guard let one = AXValueCreate(.cfRange, &range) else { return nil }
        return (ask(kAXStringForRangeParameterizedAttribute, one) as? String)?.last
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

    /// Apps go by the letter on the key, and on a Dvorak keyboard V is somewhere else.
    static func pasteKey(_ layout: TISInputSource? = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()) -> CGKeyCode {
        let usual = UInt16(kVK_ANSI_V)
        guard let raw = layout.flatMap({ TISGetInputSourceProperty($0, kTISPropertyUnicodeKeyLayoutData) }) else { return usual }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let keys = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return usual }
            func letter(_ key: UInt16) -> String {
                var dead: UInt32 = 0, length = 0, letters = [UniChar](repeating: 0, count: 4)
                UCKeyTranslate(keys, key, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8) & 0xFF, UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &letters)
                return String(utf16CodeUnits: letters, count: length).lowercased()
            }
            return ([usual] + (0..<128)).first { letter($0) == "v" } ?? usual
        }
    }

    private static func pressPaste() {
        let source = CGEventSource(stateID: .combinedSessionState), key = pasteKey()
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            // Ends with what is really held down. Otherwise ⌘ stays down for every app until the next
            // key, and a click on a link is a ⌘ click.
            event?.flags = down ? .maskCommand : CGEventSource.flagsState(.hidSystemState)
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

extension NSPasteboard {
    /// What is put on it next is not offered to the phone or to another Mac nearby.
    func emptyForThisMac() { prepareForNewContents(with: .currentHostOnly) }

    /// When somebody asks for a copy.
    func keep(_ text: String) {
        emptyForThisMac()
        setString(text, forType: .string)
    }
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
