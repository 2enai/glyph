import AppKit
import AVFoundation
import GlyphCore

/// The menu bar menu, one click after the other. Whatever opens a window is in the section `settings`.
extension SelfTest {
    /// The menu, or one of the menus inside it, as it is when it opens.
    static func menu(_ inner: String? = nil) -> NSMenu {
        let menu = NSMenu()
        delegate.menuNeedsUpdate(menu)
        guard let inner else { return menu }
        guard let found = menu.items.first(where: { $0.identifier?.rawValue == inner })?.submenu else { return NSMenu() }
        found.delegate?.menuNeedsUpdate?(found)
        return found
    }
    static func line(_ id: String, in inner: String? = nil) -> NSMenuItem? { menu(inner).items.first { $0.identifier?.rawValue == id } }
    /// False when there is no such line.
    @discardableResult
    static func choose(_ id: String, in inner: String? = nil, at number: Int = 0) -> Bool {
        let menu = menu(inner)
        let lines = menu.items.indices.filter { menu.items[$0].identifier?.rawValue == id }
        guard lines.indices.contains(number) else { return false }
        menu.performActionForItem(at: lines[number])
        return true
    }

    static func menuBar() async {
        app.onPhaseChange = nil  // no floating window
        let prefs = app.prefs
        func titles(_ menu: NSMenu) -> [String] { menu.items.map(\.title) }

        check("no history, no lines for it", line("copy") == nil && line("history") == nil, "\(titles(menu()))")
        prefs.history = (1...3).map { HistoryItem(text: "第 \($0) 条") }
        check("three fit into the menu", menu().items.count { $0.identifier?.rawValue == "copy" } == 3 && line("history") == nil, "\(titles(menu()))")
        prefs.history = (1...30).map { HistoryItem(text: "第 \($0) 条") }
        let older = menu("history").items.filter { $0.identifier?.rawValue == "copy" }.map(\.title)
        check("twenty more are one step away", older == (4...23).map { "第 \($0) 条" }, "\(older)")
        check("every line has an icon", menu().items.allSatisfy { $0.isSeparatorItem || $0.image != nil })

        let long = String(repeating: "帮我把这个 PR merge 到 main branch，\n", count: 500)
        prefs.history = Array(repeating: HistoryItem(text: long), count: 30)
        var start = Date()
        let whole = menu(), took = Date().timeIntervalSince(start)
        check("stays narrow and opens at once", whole.size.width < 300 && took < 0.05, "\(whole.size.width) points, \(took) s")
        start = Date()
        let inner = menu("history"), innerTook = Date().timeIntervalSince(start)
        check("so does the older history", inner.size.width < 340 && innerTook < 0.1, "\(inner.size.width) points, \(innerTook) s")
        check("a long text is cut", line("copy").map { $0.title.hasSuffix("…") && !$0.title.contains("\n") } == true, line("copy")?.title ?? "-")

        for (id, setting) in [("polish", \Preferences.polish), ("livePreview", \.livePreview), ("finalStop", \.finalStop), ("spacing", \.spacing)] {
            guard id != "polish" || app.installed.contains(ModelSpec.polisher.id) else { note("     no model for \(id)"); continue }
            let before = prefs[keyPath: setting], shown = line(id, in: "recognition")?.state == .on
            choose(id, in: "recognition")
            let middle = prefs[keyPath: setting], shownThen = line(id, in: "recognition")?.state == .on
            choose(id, in: "recognition")
            check("switch \(id)", before == shown && middle == !before && shownThen == middle && prefs[keyPath: setting] == before)
        }
        let engine = prefs.engine
        choose("engine.apple", in: "recognition")
        check("choose an engine", prefs.engine == .apple && line("engine.apple", in: "recognition")?.state == .on && line("engine.\(engine.rawValue)", in: "recognition")?.state == .off, "\(prefs.engine)")
        prefs.engine = engine

        let microphones = AudioDevices.inputs()
        check("lists every microphone", menu("microphone").items.count == microphones.count + 1, "\(titles(menu("microphone")))")
        check("starts with that of the system", menu("microphone").items.first?.state == .on)
        if let first = microphones.first {
            choose("microphone", in: "microphone", at: 1)
            check("choose a microphone", prefs.microphoneUID == first.id && menu("microphone").items[1].state == .on, prefs.microphoneUID ?? "-")
            choose("microphone", in: "microphone")
            check("and back", prefs.microphoneUID == nil)
        }
        prefs.microphoneUID = "unplugged"
        check("one that is gone falls back to the system", menu("microphone").items.first?.state == .on && prefs.microphoneUID == "unplugged")
        let virtual = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
            .devices.first { device in !microphones.contains { $0.id == device.uniqueID } }
        if let virtual {
            prefs.microphoneUID = virtual.uniqueID
            check("one that hears nothing is listed only when it was chosen", menu("microphone").items.count == microphones.count + 2
                && menu("microphone").items.contains { $0.state == .on && $0.title == MenuText.fit(virtual.localizedName, MenuText.wide) }, "\(titles(menu("microphone")))")
        }
        prefs.microphoneUID = nil
        note("     microphones: \(titles(menu("microphone")))")

        let words = prefs.vocabulary
        prefs.addWords("  Kubernetes \n\nQwen\nKubernetes")
        check("a new word is added once", prefs.vocabulary == words + ["Kubernetes"], "\(prefs.vocabulary)")

        choose("toggle")
        check("start", await started() && line("toggle")?.title == "完成", line("toggle")?.title ?? "-")
        await pause(0.3)
        choose("toggle")
        check("finish", phase != .recording)
        app.dictation.cancel()
        app.dictation.start()
        await wait(8) { app.dictation.liveText.count > 5 }
        check("nothing to recover while talking", line("recover") == nil)
        app.dictation.cancel()
        check("shows what was cancelled", line("recover")?.title.hasPrefix("明天") == true, "\(titles(menu()))")
        var recovered = ""
        app.dictation.deliverOverride = { recovered = $0; return .inserted }
        choose("recover")
        await wait(8) { !phase.isBusy }
        check("recovers it", recovered.hasPrefix("明天") && line("recover") == nil, recovered)

        // Last, because the clipboard may be in use. It gets its content back right after.
        prefs.history = [HistoryItem(text: long), HistoryItem(text: "二"), HistoryItem(text: "三"), HistoryItem(text: "四"), HistoryItem(text: "五")]
        let board = NSPasteboard.general
        choose("copy", at: 1)
        let second = board.string(forType: .string)
        choose("copy", in: "history", at: 1)
        let fifth = board.string(forType: .string)
        choose("copy")
        check("copies the line that was clicked", second == "二" && fifth == "五", "\(second ?? "-") \(fifth ?? "-")")
        check("and all of it", board.string(forType: .string) == long)
    }

    /// Answers the small question about a new word, which holds up everything else while it is open.
    static func answer(_ text: String, _ button: String, after delay: Double) {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let timer = Timer(timeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard let window = NSApp.modalWindow, let content = window.contentView else { return check("the question is on screen", false) }
                DevTools.capture(content, "\(folder)/word.png")
                check("the question has the keyboard", NSApp.isActive && window.isKeyWindow, "active \(NSApp.isActive), key \(window.isKeyWindow)")
                if let editor = window.firstResponder as? NSTextView { editor.insertText(text, replacementRange: editor.selectedRange()) }
                all(content).compactMap { $0 as? NSButton }.first { $0.title == button }?.performClick(nil)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
}
