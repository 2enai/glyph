import AppKit
import GlyphCore
import SwiftUI

/// Settings window.
extension SelfTest {
    struct Node { var role, label, value: String; var frame: CGRect; var element: AXUIElement }

    /// Reads our own window the way VoiceOver does. For its own process macOS answers on the
    /// calling thread, so this stays on the main one: from any other, SwiftUI can lock up.
    static func nodes() -> [Node] {
        let pid = ProcessInfo.processInfo.processIdentifier
        func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
        }
        var found: [Node] = []
        func visit(_ e: AXUIElement, _ depth: Int) {
            guard depth < 30, found.count < 600 else { return }
            var frame = CGRect.zero
            if let value = get(e, "AXFrame") { AXValueGetValue(value as! AXValue, .cgRect, &frame) }
            let label = ["AXTitle", "AXDescription"].compactMap { get(e, $0) as? String }.filter { !$0.isEmpty }.joined(separator: " | ")
            found.append(Node(role: get(e, "AXRole") as? String ?? "?", label: label,
                              value: get(e, "AXValue").map { "\($0)" } ?? "", frame: frame, element: e))
            for child in get(e, "AXChildren") as? [AXUIElement] ?? [] { visit(child, depth + 1) }
        }
        for window in get(AXUIElementCreateApplication(pid), "AXWindows") as? [AXUIElement] ?? [] { visit(window, 0) }
        return found
    }

    static var window: NSWindow { delegate.window! }

    /// Somebody using the Mac meanwhile is not a failure of Glyph.
    static func requireActive() {
        let isOpen = delegate.window?.isVisible == true
        guard !NSApp.isActive || !isOpen else { return }
        note("STOPPED: \(isOpen ? "another app came to the front" : "the window was closed") (\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"))")
        leave(2)
    }
    private static func missing(_ name: String) {
        requireActive()
        check("\(name) is on the page", false, "on \(app.page)")
        DevTools.capture(window.contentView!, "\(folder)/missing-\(failures).png")
    }

    /// Scrolls a control into view and says where it ended up.
    static func reveal(_ node: Node) async -> CGRect {
        func place() -> CGRect {
            var value: CFTypeRef?, frame = node.frame
            if AXUIElementCopyAttributeValue(node.element, "AXFrame" as CFString, &value) == .success {
                AXValueGetValue(value as! AXValue, .cgRect, &frame)
            }
            return frame
        }
        func scrollers(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollers)
        }
        let frame = place(), bottom = NSScreen.screens[0].frame.maxY - window.frame.minY
        guard frame.maxY > bottom - 30 || frame.minY < bottom - window.frame.height + 40,
              let scroller = scrollers(window.contentView!).max(by: { $0.frame.height < $1.frame.height }),
              let page = scroller.documentView else { return frame }
        let clip = scroller.contentView, target = clip.bounds.minY + frame.midY - (bottom - window.frame.height / 2)
        clip.scroll(to: CGPoint(x: 0, y: max(0, min(target, page.frame.height - clip.bounds.height))))
        scroller.reflectScrolledClipView(clip)
        await pause(0.25)
        return place()
    }

    /// A mouse click in the middle of the control, delivered to the window like any other.
    static func click(_ node: Node?, _ name: String) async {
        guard let node else { return missing(name) }
        let frame = await reveal(node)
        requireActive()
        let top = NSScreen.screens[0].frame.maxY
        let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: top - frame.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0)!, atStart: false)
        }
        await pause(0.25)
    }
    static func find(_ role: String, _ label: String) -> Node? {
        nodes().first { $0.role == role && ($0.label.contains(label) || $0.value.contains(label)) }
    }
    /// The control in the same row as a text.
    static func find(_ role: String, beside text: String) -> Node? {
        let all = nodes()
        guard let line = all.first(where: { $0.role == "AXStaticText" && $0.value == text }) else { return nil }
        return all.filter { $0.role == role && abs($0.frame.midY - line.frame.midY) < 24 }
            .min { abs($0.frame.midY - line.frame.midY) < abs($1.frame.midY - line.frame.midY) }
    }
    static func open(_ page: Page) async {
        let row = nodes().first { $0.role == "AXButton" && $0.label.contains(page.title) && $0.frame.minX < window.frame.minX + 180 }
        await click(row, "sidebar \(page.title)")
        check("sidebar opens \(page.title)", app.page == page)
        DevTools.capture(window.contentView!, "\(args[3])/\(page.rawValue).png")
    }
    static func toggle(_ text: String, _ value: () -> Bool) async {
        let before = value()
        await click(find("AXCheckBox", beside: text), text)
        let middle = value()
        await click(find("AXCheckBox", beside: text), text)
        check("switch \(text)", middle == !before && value() == before, "\(before) \(middle) \(value())")
    }
    static func choose(_ item: String, beside text: String) async {
        guard let popup = find("AXMenuButton", beside: text) else { return missing("menu \(text)") }
        let frame = await reveal(popup)
        requireActive()
        let back = CGEvent(source: nil)?.location
        // Opening and closing take as long as they take, more so on a busy Mac.
        var isOpen = false
        let center = NotificationCenter.default
        let watchers = [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)].map { name, value in
            center.addObserver(forName: name, object: nil, queue: nil) { _ in isOpen = value }
        }
        defer { watchers.forEach(center.removeObserver) }
        await pointerClick(CGPoint(x: frame.midX, y: frame.midY))
        let start = Date()
        // An open menu belongs to the app, not to the button it came from.
        let me = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        var target: CGRect?
        await wait(3) {
            if isOpen { target = place(of: item, in: me) }
            return target != nil
        }
        note("     menu \(text) opened after \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        if let target {
            await pause(0.15)
            await pointerClick(CGPoint(x: target.midX, y: target.midY))
        } else {
            requireActive()
            check("menu \(text) lists \(item)", false, "open \(isOpen), clicked \(frame), pointer at \(CGEvent(source: nil)?.location ?? .zero)")
            for down in [true, false] where isOpen {
                CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap)
            }
        }
        await wait(3) { !isOpen }
        if let back { CGWarpMouseCursorPosition(back) }
        await pause(0.3)
    }

    /// Where a menu item is on screen while its menu is open.
    static func place(of title: String, in root: AXUIElement) -> CGRect? {
        func search(_ e: AXUIElement, _ depth: Int) -> CGRect? {
            var found: CFTypeRef?, children: CFTypeRef?, value: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXTitleAttribute as CFString, &found)
            if found as? String == title, AXUIElementCopyAttributeValue(e, "AXFrame" as CFString, &value) == .success {
                var frame = CGRect.zero
                AXValueGetValue(value as! AXValue, .cgRect, &frame)
                return frame
            }
            guard depth < 6 else { return nil }
            AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &children)
            return (children as? [AXUIElement] ?? []).lazy.compactMap { search($0, depth + 1) }.first
        }
        return search(root, 0)
    }

    /// The real pointer, for the parts that belong to the system. Goes back where it was.
    static func pointerClick(_ point: CGPoint) async {
        let source = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            await pause(0.06)
            // Somebody took the mouse. The click went elsewhere, which says nothing about Glyph.
            let now = CGEvent(source: nil)?.location ?? point
            if abs(now.x - point.x) > 2 || abs(now.y - point.y) > 2 {
                note("STOPPED: the mouse was moved")
                leave(2)
            }
        }
    }

    /// Opens the menu with the pointer and clicks one title after the other.
    static func clickInMenuBar(_ titles: String...) async {
        let back = CGEvent(source: nil)?.location
        let top = NSScreen.screens[0].frame.maxY
        let icon = delegate.item.button?.window?.frame ?? .zero
        note("     menu bar icon at \(Int(icon.midX)),\(Int(top - icon.midY))")
        // Its lines can be read while it is closed.
        var isOpen = false
        let watcher = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { _ in isOpen = true }
        defer { NotificationCenter.default.removeObserver(watcher) }
        await pointerClick(CGPoint(x: icon.midX, y: top - icon.midY))
        await wait(2) { isOpen }
        check("menu: opens with a click", isOpen, "screens \(NSScreen.screens.map(\.frame)), front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
        await pause(0.5)
        let me = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        for title in titles {
            var place: CGRect?
            await wait(1) {
                var bar: CFTypeRef?
                AXUIElementCopyAttributeValue(me, "AXExtrasMenuBar" as CFString, &bar)
                place = bar.flatMap { self.place(of: title, in: $0 as! AXUIElement) }
                return place != nil
            }
            check("menu: \(title) is there", place != nil)
            guard let place else { break }
            await pointerClick(CGPoint(x: place.midX, y: place.midY))
            await pause(0.3)
        }
        if let back { CGWarpMouseCursorPosition(back) }
    }

    /// Adding a word, from the menu bar icon to the list.
    static func words() async {
        let prefs = app.prefs
        answer("新词一", "取消", after: 2.5)
        await clickInMenuBar("常用词", "添加常用词…")
        // It comes up once the menu has faded out.
        await wait(3) { NSApp.modalWindow != nil }
        await wait(3) { NSApp.modalWindow == nil }
        check("menu: a word can be left out", !prefs.vocabulary.contains("新词一"))
        answer(" 新词二 ", "添加", after: 2.5)
        await clickInMenuBar("常用词", "添加常用词…")
        await wait(3) { prefs.vocabulary.last == "新词二" }
        check("menu: a word can be added", prefs.vocabulary.last == "新词二", "\(prefs.vocabulary)")
        prefs.vocabulary.removeLast()
    }

    static func settings() async {
        let prefs = app.prefs
        let board = NSPasteboard.general

        // The menu bar menu, as far as it opens windows. The rest is in the section `menu`.
        await words()
        choose("openWords", in: "words")
        check("menu: opens the vocabulary", await wait(2) { app.page == .words && delegate.window?.isVisible == true }, "\(app.page)")
        delegate.window?.close()
        await clickInMenuBar("设置…")
        let front = await wait(2) { NSApp.isActive && delegate.window?.isKeyWindow == true }
        check("menu: settings opens the window in front", front, "window \(delegate.window != nil), active \(NSApp.isActive), front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
        guard delegate.window != nil else { return }
        if !front { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); await pause(0.5) }
        let area = window.screen?.visibleFrame ?? .zero
        // Not at the very top: a menu that opens upwards would lose its first items.
        window.setFrame(CGRect(x: area.midX - 390, y: area.minY, width: 780, height: area.height - 150), display: true)
        window.title = "Glyph 自测中"
        await pause(0.4)

        await open(.start)
        let before = window
        choose("openWords", in: "words")
        check("menu: the vocabulary comes up in the open window", app.page == .words && window === before, "\(app.page)")
        await pause(0.6)
        prefs.addWords("新词三")
        await pause(0.3)
        check("words: the page shows one that was just added", nodes().contains { $0.role == "AXTextArea" && $0.value.hasSuffix("新词三") })
        prefs.vocabulary.removeLast()
        await open(.start)
        await click(find("AXButton", "开始说话"), "talk button")
        check("talk button starts", phase == .recording)
        await wait(4) { app.dictation.recorder.count >= app.dictation.simulatedAudio!.count }
        await click(find("AXButton", "说完了"), "done button")
        await wait(8) { !phase.isBusy }
        await pause(0.3)
        let said = prefs.history.first?.text ?? ""
        let shown = nodes().contains { ["AXTextField", "AXTextArea"].contains($0.role) && $0.value == said }
        check("talk button: text appears on the page", !said.isEmpty && shown, said)

        await open(.recognition)
        for (label, engine) in [("Qwen3-ASR 1.7B", EngineChoice.qwenLarge), ("苹果系统识别", .apple)] {
            await click(find("AXButton", label), label)
            await check("engine \(label)", within: 1.5, "\(prefs.engine)") { prefs.engine == engine }
        }
        for (label, id) in [("粤语", "yue-CN"), ("English (US)", "en-US"), ("普通话（可夹英文）", "zh-CN")] {
            await choose(label, beside: "主要语言")
            await check("language \(label)", within: 1.5, prefs.appleLocale) { prefs.appleLocale == id }
        }
        await click(find("AXButton", "Qwen3-ASR 0.6B"), "0.6B")
        await check("engine Qwen3-ASR 0.6B", within: 1.5) { prefs.engine == .qwenSmall }
        await toggle("AI 整理") { prefs.polish }
        await toggle("边说边显示文字") { prefs.livePreview }
        await toggle("句末加句号") { prefs.finalStop }
        await toggle("中英文之间加空格") { prefs.spacing }
        for (label, source) in [("Hugging Face", DownloadSource.huggingFace), ("ModelScope", .modelScope), ("自动选快的", .automatic)] {
            await choose(label, beside: "下载源")
            await check("download from \(label)", within: 1.5) { prefs.downloadSource == source }
        }

        let spec = ModelSpec.asrSmall
        await click(find("AXButton", beside: spec.id), "delete button")
        check("delete asks first", app.store.isInstalled(spec))
        if let button = find("AXButton", "删除模型") { AXUIElementPerformAction(button.element, kAXPressAction as CFString) } else { missing("delete model button") }
        await check("delete removes the model", within: 1.5) { !app.store.isInstalled(spec) && !app.installed.contains(spec.id) }
        app.dictation.start()
        check("the other model steps in", phase == .recording && app.usableEngine == .qwenLarge, "\(phase)")
        app.dictation.cancel()
        app.remove(.asrLarge)
        app.dictation.start()
        check("without a model it says so", phase == .failed("识别模型还没下载，打开 Glyph 设置下载"), "\(phase)")
        await wait(4) { phase == .idle }
        await click(find("AXButton", "下载 "), "download button")
        check("download starts and shows progress", await wait(15) { (app.downloads[spec.id] ?? 0) > 0.005 }, "\(app.downloads) \(app.downloadErrors)")
        await click(find("AXButton", "暂停"), "pause button")
        check("download can be paused", await wait(3) { app.downloads[spec.id] == nil } && app.downloadErrors[spec.id] == nil, "\(app.downloadErrors)")
        prefs.engine = .apple

        await open(.words)
        await click(find("AXTextArea", "常用词"), "word list")
        if let editor = window.firstResponder as? NSTextView {
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            editor.insertText("\n  新词  \n\n", replacementRange: editor.selectedRange())
        }
        await pause(0.2)
        check("words are saved, trimmed", prefs.vocabulary.last == "新词" && prefs.vocabulary.first == "Qwen", "\(prefs.vocabulary)")

        await open(.device)
        await click(find("AXButton", "连接一个按钮"), "connect button")
        check("device: waits for a button", app.isLearningDevice)
        await click(find("AXButton", "取消"), "cancel button")
        check("device: can be cancelled", !app.isLearningDevice)
        prefs.device = DeviceBinding(vendorID: 1, productID: 1, deviceName: "测试按钮", usagePage: 9, usage: 4)
        await pause(0.2)
        await click(find("AXButton", "解除"), "forget button")
        check("device: can be removed", prefs.device == nil)
        await toggle("允许用链接控制") { prefs.allowsLinks }

        prefs.history = [HistoryItem(text: "第一条"), HistoryItem(text: "第二条", raw: "呃第二条")]
        await open(.history)
        await click(nodes().last { $0.role == "AXButton" && $0.label.contains("复制") }, "copy button")
        check("history: copy", board.string(forType: .string) == "第二条", board.string(forType: .string) ?? "-")
        await click(find("AXButton", "清空"), "clear button")
        check("history: asks first", prefs.history.count == 2)
        if let button = find("AXButton", "全部清空") { AXUIElementPerformAction(button.element, kAXPressAction as CFString) } else { missing("clear all button") }
        await pause(0.4)
        check("history: clear", prefs.history.isEmpty)

        func type(_ text: String) async {
            guard let editor = window.firstResponder as? NSTextView else { return check("a text field is active", false) }
            editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            await pause(0.2)
        }
        prefs.history = [HistoryItem(text: "通知 Cod 测一下")]
        await pause(0.2)
        var cursors: [NSRange?] = []
        for i in 0..<10 {
            await click(find("AXButton", "改正"), "correct button")
            cursors.append((window.firstResponder as? NSTextView)?.selectedRange())
            if i < 9 { window.firstResponder?.doCommand(by: #selector(NSResponder.cancelOperation(_:))); await pause(0.1) }
        }
        let end = NSRange(location: ("通知 Cod 测一下" as NSString).length, length: 0)
        check("history: the cursor is at the end, ten times", cursors.allSatisfy { $0 == end }, "\(cursors)")
        await type("通知 QB 测一下")
        // What a click on the icon in the Dock does.
        _ = delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
        await pause(0.4)
        check("history: opening Glyph again keeps the edit", app.page == .history && (window.firstResponder as? NSTextView)?.string == "通知 QB 测一下")
        app.dictation.start()
        await wait(4) { app.dictation.recorder.count >= app.dictation.simulatedAudio!.count }
        app.dictation.finish()
        await wait(8) { !phase.isBusy }
        check("history: talking into the field adds to it", prefs.history.count == 1
            && (window.firstResponder as? NSTextView)?.string.hasPrefix("通知 QB 测一下明天") == true, (window.firstResponder as? NSTextView)?.string ?? "-")
        await type("通知 QB 测一下")
        await click(find("AXButton", "改好了"), "done button")
        check("history: asks about the word", find("AXStaticText", "以后都把“Cod”改成“QB”？") != nil)
        DevTools.capture(window.contentView!, "\(folder)/history-asks.png")
        // A typo in the correction.
        await click(find("AXButton", "改正"), "correct button")
        await type("通知 QA 测一下")
        await click(find("AXButton", "改好了"), "done button")
        check("history: correcting changes the text", prefs.history.first?.text == "通知 QA 测一下", prefs.history.first?.text ?? "-")
        check("history: nothing is remembered without asking", prefs.corrections.isEmpty)
        await click(find("AXButton", "记住"), "remember button")
        check("history: the word is remembered", prefs.corrections == [Correction(heard: "Cod", meant: "QA")], "\(prefs.corrections)")
        DevTools.capture(window.contentView!, "\(folder)/history-corrected.png")
        prefs.history = [HistoryItem(text: "QA 是一种鱼", raw: "Cod 是一种鱼")]
        await pause(0.2)
        check("history: a corrected word is not shown as spoken", find("AXStaticText", "原话") == nil)
        await click(find("AXButton", "改正"), "correct button")
        await type("Cod 是一种鱼")
        await click(find("AXButton", "改好了"), "done button")
        check("history: taking a correction back asks to stop", find("AXStaticText", "以后不再改“Cod”？") != nil)
        await click(find("AXButton", "照旧"), "keep button")
        check("history: it can stay", prefs.corrections == [Correction(heard: "Cod", meant: "QA")], "\(prefs.corrections)")
        check("history: still nothing wrong shown as spoken", find("AXStaticText", "原话") == nil)
        // Correct, answer, then edit the same sentence once more.
        prefs.history = [HistoryItem(text: "QA 也是一种鱼", raw: "Cod 也是一种鱼")]
        await pause(0.2)
        await click(find("AXButton", "改正"), "correct button")
        await type("Code 也是一种鱼")
        await click(find("AXButton", "改好了"), "done button")
        await click(find("AXButton", "记住"), "remember button")
        check("history: the older correction is replaced", prefs.corrections == [Correction(heard: "Cod", meant: "Code")], "\(prefs.corrections)")
        await click(find("AXButton", "改正"), "correct button")
        await type("Code 也是一种鱼。")
        await click(find("AXButton", "改好了"), "done button")
        check("history: a full stop asks nothing", prefs.history.first?.text.hasSuffix("。") == true && find("AXButton", "记住") == nil)
        // A typo, remembered, and corrected after a look at another page.
        (prefs.history, prefs.corrections) = ([HistoryItem(text: "通知一下 Cod")], [])
        await pause(0.2)
        for word in ["Code", "QA"] {
            await click(find("AXButton", "改正"), "correct button")
            await type("通知一下 \(word)")
            await click(find("AXButton", "改好了"), "done button")
            await click(find("AXButton", "记住"), "remember button")
            if word == "Code" { await open(.words); await open(.history) }
        }
        check("history: a typo can be corrected later", prefs.corrections == [Correction(heard: "Cod", meant: "QA")], "\(prefs.corrections)")
        // The correction is gone, and older texts are put right one by one.
        (prefs.history, prefs.corrections) = ([HistoryItem(text: "QA 是一种鱼", raw: "Cod 是一种鱼")], [])
        await pause(0.2)
        await click(find("AXButton", "改正"), "correct button")
        await type("Cod 是一种鱼")
        await click(find("AXButton", "改好了"), "done button")
        check("history: nothing to learn about a word never heard", prefs.history.first?.text == "Cod 是一种鱼" && find("AXButton", "记住") == nil)
        prefs.corrections = [Correction(heard: "Cod", meant: "QA")]

        await open(.words)
        await click(find("AXButton", beside: "Cod"), "delete correction")
        check("words: a correction can be deleted", prefs.corrections.isEmpty, "\(prefs.corrections)")
        await click(nodes().first { $0.role.hasPrefix("AXText") && $0.label.contains("听到的") }, "heard field")
        await type("开会")
        await click(nodes().first { $0.role.hasPrefix("AXText") && $0.label.contains("应该是") }, "meant field")
        await type("聚餐")
        await click(find("AXButton", "添加"), "add button")
        check("words: a correction can be added", prefs.corrections == [Correction(heard: "开会", meant: "聚餐")], "\(prefs.corrections)")
        var typed = ""
        app.dictation.deliverOverride = { typed = $0; return .inserted }
        app.dictation.start()
        await wait(4) { app.dictation.recorder.count >= app.dictation.simulatedAudio!.count }
        app.dictation.finish()
        await wait(8) { !phase.isBusy }
        app.dictation.deliverOverride = nil
        check("a dictation uses the correction", typed.contains("聚餐"), typed)

        prefs.history = [HistoryItem(text: "会被清掉")]
        await open(.general)
        for key in TriggerKey.allCases {
            let others = prefs.triggers
            await choose(key.title, beside: "快捷键")
            await check("shortcut menu adds \(key.title)", within: 1.5, "\(prefs.keys)") { prefs.triggers == others.union([key]) }
            await pause(0.2)
            let question = "\(key.name) 按几下开始"
            check("asks how often only where it matters", (find("AXMenuButton", beside: question) != nil) == key.canTapOnce)
            guard key == .fn else { continue }
            await choose("两下", beside: question)
            await check("press Fn twice", within: 1.5) { !prefs.startsWithOneTap(.fn) }
            await choose("一下，按住也行", beside: question)
            await check("press Fn once", within: 1.5) { prefs.startsWithOneTap(.fn) }
        }
        for key in TriggerKey.allCases {
            await choose(key.title, beside: "快捷键")
            await check("shortcut menu removes \(key.title)", within: 1.5, "\(prefs.keys)") { !prefs.triggers.contains(key) }
            await pause(0.2)
        }
        if let device = AudioDevices.inputs().first(where: { $0.name.contains("MacBook") }) {
            await choose(device.name, beside: "麦克风")
            check("microphone \(device.name)", prefs.microphoneUID == device.id)
            await choose("跟随系统", beside: "麦克风")
            check("microphone follows the system", prefs.microphoneUID == nil)
        }
        await choose("English", beside: "界面语言")
        check("language: English at once", prefs.language == .english && find("AXButton", "Vocabulary") != nil
            && find("AXStaticText", "Play a sound at start and finish") != nil)
        check("language: English menus", line("openSettings")?.title == "Settings…" && NSApp.mainMenu?.items.last?.submenu?.title == "Window",
              "\(menu().items.map(\.title)) \(NSApp.mainMenu?.items.map { $0.submenu?.title ?? "-" } ?? [])")
        DevTools.capture(window.contentView!, "\(folder)/general-english.png")
        await choose("简体中文", beside: "Language")
        check("language: Chinese at once", prefs.language == .chinese && find("AXButton", "常用词") != nil && find("AXStaticText", "界面语言") != nil)
        await choose("跟随系统", beside: "界面语言")
        check("language: follows the system", prefs.language == nil && find("AXStaticText", "界面语言") != nil)
        await toggle("开始和结束时播放提示音") { prefs.sounds }
        await toggle("保留历史") { prefs.keepHistory }
        check("turning history off clears it", prefs.history.isEmpty)
        // Registers the copy it runs from, so only for the installed one. Ends where it began.
        if Bundle.main.bundlePath == "/Applications/Glyph.app" { await toggle("登录时启动") { app.launchesAtLogin } }

        window.performClose(nil)
        check("closing the window", delegate.window?.isVisible != true)
        _ = delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        check("opening Glyph again shows it", await wait(1) { delegate.window?.isVisible == true })
    }
}
