import AppKit
import GlyphCore

/// The menu bar menu: what was said lately, and the settings that change often.
extension AppDelegate {
    /// What the user said is shown as it is, with an icon for what a click does.
    func menuNeedsUpdate(_ menu: NSMenu) {
        app.refreshPermissions()
        menu.removeAllItems()
        let prefs = app.prefs
        if !app.isReady {
            menu.addItem(MenuLine("openStart", L("完成设置…"), .symbol("exclamationmark.circle")) { [self] in showSettings(.start) })
            menu.addItem(.separator())
        }

        let isRecording = app.dictation.phase == .recording
        menu.addItem(MenuLine("toggle", isRecording ? L("完成") : L("开始说话"), menuBarImage(active: isRecording, size: 15)) { [self] in app.dictation.toggle() })
        if let words = app.dictation.unfinished?.text, !app.dictation.phase.isBusy {
            let what = L("找回刚才没输入的话")
            let line = MenuLine("recover", words.isEmpty ? what : MenuText.fit(words), .symbol("arrow.uturn.backward")) { [self] in app.dictation.recover() }
            if !words.isEmpty { line.explain(what) }
            menu.addItem(line)
        }

        if !prefs.history.isEmpty {
            menu.addItem(.separator())
            for item in prefs.history.prefix(MenuText.recent) { menu.addItem(copyLine(item, .symbol("doc.on.doc"))) }
            if prefs.history.count > MenuText.recent {
                menu.addItem(submenu("history", L("更多历史"), "clock") { [self] menu in
                    for item in prefs.history.dropFirst(MenuText.recent).prefix(MenuText.older) { menu.addItem(copyLine(item, nil, width: MenuText.wide)) }
                    menu.addItem(.separator())
                    menu.addItem(MenuLine("openHistory", L("全部历史…")) { [self] in turn(to: .history) })
                })
            }
        }

        menu.addItem(.separator())
        menu.addItem(submenu("words", Page.words.title, "text.book.closed") { [self] menu in
            menu.addItem(MenuLine("addWord", L("添加常用词…")) { [self] in askForWord() })
            menu.addItem(MenuLine("openWords", L("全部常用词…")) { [self] in turn(to: .words) })
        })
        menu.addItem(submenu("microphone", L("麦克风"), "mic") { menu in
            let devices = AudioDevices.inputs()
            // One that is unplugged comes back by itself. Until then Glyph uses the one of the system.
            let chosen = devices.first { $0.id == prefs.microphoneUID }?.id
            for (id, name) in [(nil, L("跟随系统"))] + devices.map({ ($0.id, $0.name) }) {
                menu.addItem(MenuLine("microphone", MenuText.fit(name, MenuText.wide), isOn: chosen == id) { prefs.microphoneUID = id })
            }
        })
        menu.addItem(submenu("recognition", Page.recognition.title, "waveform") { [self] in fillRecognition($0) })
        menu.addItem(recorderLine())

        menu.addItem(.separator())
        if let line = updateLine() { menu.addItem(line) }
        menu.addItem(MenuLine("openSettings", L("设置…"), .symbol("gearshape"), key: ",") { [self] in showSettings() })
        menu.addItem(MenuLine("quit", L("退出 Glyph"), .symbol("power"), key: "q") { NSApp.terminate(nil) })
    }

    private func fillRecognition(_ menu: NSMenu) {
        let prefs = app.prefs
        /// What needs a download first is turned on as well, and the page shows the button for it.
        func line(_ id: String, _ title: String, isOn: Bool, needs spec: ModelSpec? = nil, change: @escaping () -> Void) {
            let isMissing = spec.map { !app.installed.contains($0.id) } ?? false
            menu.addItem(MenuLine(id, isMissing ? title + "…" : title, isOn: isOn) { [self] in
                change()
                if isMissing { turn(to: .recognition) }
                app.dictation.preload()
            })
        }
        for (engine, name) in [(EngineChoice.qwenLarge, "Qwen3-ASR 1.7B"), (.qwenSmall, "Qwen3-ASR 0.6B"), (.apple, L("苹果系统识别"))] {
            line("engine.\(engine.rawValue)", name, isOn: prefs.engine == engine, needs: engine.spec) { prefs.engine = engine }
        }
        menu.addItem(.separator())
        line("polish", L("AI 整理"), isOn: prefs.polish, needs: prefs.polish ? nil : .polisher) { prefs.polish.toggle() }
        for (id, title, setting) in [
            ("livePreview", L("边说边显示文字"), \Preferences.livePreview),
            ("finalStop", L("句末加句号"), \.finalStop),
            ("spacing", L("中英文之间加空格"), \.spacing),
        ] {
            menu.addItem(MenuLine(id, title, isOn: prefs[keyPath: setting]) { prefs[keyPath: setting].toggle() })
        }
    }

    /// Only there when there is something to do.
    private func updateLine() -> MenuLine? {
        let updater = app.updater, icon = NSImage.symbol("arrow.down.circle")
        guard let version = updater.newer?.version else { return nil }
        if case .downloading(let part) = updater.state {
            return MenuLine("updating", L("正在更新，\(part.formatted(.percent.precision(.fractionLength(0))))"), icon) { [self] in turn(to: .general) }
        }
        return MenuLine("update", updater.canReplace ? L("更新到 \(version)") : L("下载 \(version)…"), icon) { updater.update() }
    }

    private func recorderLine() -> MenuLine {
        let icon = NSImage.symbol("dot.radiowaves.left.and.right")
        return switch app.bean.state {
        case .ready: MenuLine("disconnectRecorder", L("断开录音豆"), icon) { [self] in app.bean.disconnect() }
        case .searching, .connecting: MenuLine("disconnectRecorder", L("取消连接录音豆"), icon) { [self] in app.bean.disconnect() }
        default: MenuLine("connectRecorder", L("连接录音豆"), icon) { [self] in connectRecorder() }
        }
    }

    /// The text of ten minutes would cover the screen, so what the pointer brings up is cut as well.
    private func copyLine(_ item: HistoryItem, _ icon: NSImage?, width: CGFloat = MenuText.width) -> MenuLine {
        let line = MenuLine("copy", MenuText.fit(item.text, width), icon) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.text, forType: .string)
        }
        line.explain(L("复制"))
        if line.title.hasSuffix("…") { line.toolTip = item.text.count > 400 ? item.text.prefix(400) + "…" : item.text }
        return line
    }

    private func submenu(_ id: String, _ title: String, _ icon: String, fill: @escaping (NSMenu) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.identifier = .init(id)
        item.image = .symbol(icon)
        item.submenu = LazyMenu(fill)
        return item
    }

    /// A small question instead of the settings. Words can be said into it, too.
    private func askForWord() {
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 230, height: 24))
        field.setAccessibilityLabel(L("添加常用词"))
        let alert = NSAlert()
        alert.messageText = L("添加常用词")
        alert.informativeText = L("人名、产品名、技术词，写成你想要的样子")
        alert.accessoryView = field
        alert.addButton(withTitle: L("添加"))
        alert.addButton(withTitle: L("取消"))
        alert.layout()
        alert.window.makeFirstResponder(field)
        let front = NSWorkspace.shared.frontmostApplication
        bringForward(alert.window)
        if alert.runModal() == .alertFirstButtonReturn { app.prefs.addWords(field.stringValue) }
        // Back to where the user was typing.
        if front != .current { front?.activate() }
    }
}

/// One line of the menu and what it does.
final class MenuLine: NSMenuItem {
    private let run: () -> Void

    init(_ id: String, _ title: String, _ icon: NSImage? = nil, isOn: Bool = false, key: String = "", run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: key)
        target = self
        identifier = .init(id)
        image = icon
        state = isOn ? .on : .off
    }
    required init(coder: NSCoder) { fatalError("not from a file") }

    /// The title is what the user said, so this says what a click does with it.
    func explain(_ what: String) {
        toolTip = what
        setAccessibilityLabel("\(what): \(title)")
    }

    @objc private func choose() { run() }
}

/// Filled when it opens, so that the menu itself opens at once.
final class LazyMenu: NSMenu, NSMenuDelegate {
    private let fill: (NSMenu) -> Void

    init(_ fill: @escaping (NSMenu) -> Void) {
        self.fill = fill
        super.init(title: "")
        delegate = self
    }
    required init(coder: NSCoder) { fatalError("not from a file") }

    func menuNeedsUpdate(_ menu: NSMenu) {
        removeAllItems()
        fill(self)
    }
}

/// Keeps the menu narrow whatever was said.
enum MenuText {
    static let width: CGFloat = 170, wide: CGFloat = 240
    /// How much of the history is in the menu itself, and how much more is one step away.
    static let recent = 3, older = 20

    static func fit(_ text: String, _ width: CGFloat = width) -> String {
        let font = NSFont.menuFont(ofSize: 0)
        func isWide(_ s: String) -> Bool { (s as NSString).size(withAttributes: [.font: font]).width > width }
        // More never fits, and a dictation can be ten minutes long.
        let line = text.prefix(200).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard isWide(line) || text.count > 200 else { return line }
        // Halving instead of taking one letter after the other: twenty of these are shown at once.
        let letters = Array(line)
        var fits = 0, tooMany = letters.count + 1
        while tooMany - fits > 1 {
            let middle = (fits + tooMany) / 2
            if isWide(String(letters[..<middle]) + "…") { tooMany = middle } else { fits = middle }
        }
        return String(letters[..<fits]).trimmingCharacters(in: .whitespaces) + "…"
    }
}

private extension NSImage {
    static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    }
}
