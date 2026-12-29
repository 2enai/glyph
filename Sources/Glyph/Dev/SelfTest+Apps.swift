import AppKit
import GlyphCore

/// Typing into real apps.
extension SelfTest {
    /// Fresh copies of real apps with throwaway profiles, so nothing of the user's is touched.
    static func apps() async {
        note("accessibility \(AXIsProcessTrusted())")
        await app.dictation.service.warmUpPolisher()
        try? await app.dictation.service.warmUp(engine: .qwenSmall, appleLocale: "zh-CN")
        func put(_ name: String, _ text: String, mode: Int = 0o644) -> String {
            let path = "\(folder)/\(name)"
            FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: mode])
            return path
        }
        func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
        let page = put("page.html", """
            <meta charset=utf-8><title>空</title><textarea id=t autofocus rows=5 cols=50></textarea>
            <script>t.focus(); t.oninput = () => document.title = t.value</script>
            """)
        let typed = folder + "/terminal.txt"
        _ = put("terminal.txt", "")
        let command = put("terminal.command", "#!/bin/sh\nstty -icanon -echo\nexec cat > '\(typed)'\n", mode: 0o755)
        let note1 = put("textedit.txt", ""), code = put("code.txt", "")
        try? FileManager.default.createDirectory(atPath: folder + "/code/User", withIntermediateDirectories: true)
        _ = put("code/User/settings.json", #"{"files.autoSave":"afterDelay","files.autoSaveDelay":100,"workbench.startupEditor":"none","telemetry.telemetryLevel":"off","update.mode":"none"}"#)

        let quiet = ["--use-mock-keychain", "--no-first-run", "--no-default-browser-check"]
        await dictate(into: "TextEdit", "/System/Applications/TextEdit.app", opening: note1) { focusedText("AXValue") }
        await dictate(into: "Terminal", "/System/Applications/Utilities/Terminal.app", opening: command) { read(typed) }
        await dictate(into: "Chrome", "/Applications/Google Chrome.app",
                      arguments: quiet + ["--user-data-dir=\(folder)/chrome", "--app=file://\(page)"], settle: 3) { windowTitle() }
        await dictate(into: "VS Code (Electron)", "/Applications/Visual Studio Code.app",
                      arguments: quiet + ["--user-data-dir=\(folder)/code", "--extensions-dir=\(folder)/extensions",
                                          "--disable-workspace-trust", "--skip-welcome", "--skip-release-notes", code],
                      settle: 6) { read(code) }
    }

    static func focusedText(_ name: String) -> String {
        var element: CFTypeRef?, value: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(target.processIdentifier), kAXFocusedUIElementAttribute as CFString, &element)
        guard let element else { return "" }
        AXUIElementCopyAttributeValue(element as! AXUIElement, name as CFString, &value)
        return value as? String ?? ""
    }
    static func windowTitle() -> String {
        var window: CFTypeRef?, title: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(target.processIdentifier), kAXFocusedWindowAttribute as CFString, &window)
        guard let window else { return "" }
        AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title)
        return title as? String ?? ""
    }

    static func dictate(
        into name: String, _ path: String, opening file: String? = nil, arguments: [String] = [], settle: Double = 1.5,
        read: () -> String
    ) async {
        guard FileManager.default.fileExists(atPath: path) else { return note("     \(name) is not installed") }
        let how = NSWorkspace.OpenConfiguration()
        how.createsNewApplicationInstance = true
        how.arguments = arguments
        let place = URL(fileURLWithPath: path)
        target = if let file {
            try? await NSWorkspace.shared.open([URL(fileURLWithPath: file)], withApplicationAt: place, configuration: how)
        } else {
            try? await NSWorkspace.shared.openApplication(at: place, configuration: how)
        }
        guard target != nil, await wait(12, until: { inFront }) else { return check("\(name): opens", false) }
        defer { target.forceTerminate() }
        await pause(settle)
        requireFront()
        let focus = await TextInserter.currentDelivery().0
        app.dictation.start()
        await wait(6) { app.dictation.recorder.count >= app.dictation.simulatedAudio!.count }
        requireFront()
        app.dictation.finish()
        await wait(8) { requireFront(); return !phase.isBusy }
        let ended = phase
        let text = app.prefs.history.first?.text ?? "-"
        let arrived = await wait(3) { read().contains(text) }
        check("\(name): text typed in", arrived, "\(read()) instead of \(text)")
        check("\(name): window is gone at once", ended == .idle, "\(ended), focus \(focus)")
        app.prefs.history = []
        await wait(3) { phase == .idle }
    }
}
