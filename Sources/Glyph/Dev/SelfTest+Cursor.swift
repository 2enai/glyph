import AppKit
import GlyphCore

/// Whether a space comes first in the text boxes of web pages, which also Slack, ChatGPT and most
/// chat apps are made of. Every editor builds them in its own way. Types nothing, so it can run
/// behind whatever is in front.
extension SelfTest {
    /// What is in the box, with the cursor at |, and whether "Can you" needs a space there.
    private static let boxes: [(name: String, html: String, space: Bool)] = [
        ("empty field", "<input value='|'>", false),
        ("field", "<input value='Hi|'>", true),
        ("field, cursor in front", "<input value='|Hi'>", false),
        ("text area", "<textarea>Hi|</textarea>", true),
        ("text area, new line", "<textarea>Hi\n|</textarea>", false),
        ("text area, after a space", "<textarea>Hi |</textarea>", false),
        ("empty editor", "<div contenteditable><p>|<br></p></div>", false),
        ("editor", "<div contenteditable><p>Hi|</p></div>", true),
        ("editor, bold end", "<div contenteditable><p>Oh <b>Hi|</b></p></div>", true),
        ("editor, new paragraph", "<div contenteditable><p>Hi</p><p>|<br></p></div>", false),
        ("editor, in front of a paragraph", "<div contenteditable><p>Hi</p><p>|Yo</p></div>", false),
        ("editor, second paragraph", "<div contenteditable><p>Hi</p><p>Yo|</p></div>", true),
        ("editor, line break", "<div contenteditable>Hi<br>|<br></div>", false),
        ("editor, lines as boxes", "<div contenteditable><div>Hi</div><div>|<br></div></div>", false),
        ("editor with a hint", "<div contenteditable><p class=hint data-hint='Ask anything'>|<br></p></div>", false),
        ("editor with a hint around", "<div contenteditable class=hint data-hint='Ask anything'><p>|<br></p></div>", false),
        ("editor, new point", "<div contenteditable><ul><li>Hi</li><li>|<br></li></ul></div>", false),
        ("editor, new number", "<div contenteditable><ol><li>Hi</li><li>|<br></li></ol></div>", false),
        ("editor, behind an emoji", "<div contenteditable><p>Hi 😀|</p></div>", false),
        ("editor, wrapped line", "<div contenteditable style='width: 90px'><p>All of this takes several lines|</p></div>", true),
        ("editor, after a name", "<div contenteditable><p>Hi <span contenteditable=false>@Bob</span>&nbsp;|</p></div>", false),
    ]

    private static let page = """
        <meta charset=utf-8><title>-</title>
        <style>.hint::before { content: attr(data-hint); float: left; height: 0; color: gray; pointer-events: none }</style>
        <body><script>
        function show(number, html) {
            if (window.shown === number) return
            window.shown = number
            document.body.innerHTML = html
            const box = document.body.firstElementChild
            box.focus()
            if ('value' in box) {
                const at = box.value.indexOf('|')
                box.value = box.value.replace('|', '')
                box.setSelectionRange(at, at)
            } else {
                box.setAttribute('role', 'textbox')
                const all = document.createTreeWalker(box, NodeFilter.SHOW_TEXT)
                while (all.nextNode()) {
                    const text = all.currentNode, at = text.data.indexOf('|')
                    if (at < 0) continue
                    if (text.data === '|') {
                        const parent = text.parentNode, index = [...parent.childNodes].indexOf(text)
                        text.remove()
                        getSelection().collapse(parent, index)
                    } else {
                        text.deleteData(at, 1)
                        getSelection().collapse(text, at)
                    }
                    break
                }
            }
            setTimeout(() => document.title = 'box ' + number + '.', 100)
        }
        setInterval(() => {
            const next = document.createElement('script')
            next.src = 'next.js?' + Date.now()
            next.onload = () => next.remove()
            document.head.append(next)
        }, 60)
        </script>
        """

    static func cursor() async {
        try? page.write(toFile: folder + "/page.html", atomically: true, encoding: .utf8)
        await cursor(in: "WebKit", Bundle.main.bundlePath, ["--target", folder, "--page"])

        guard let browser = testBrowser else {
            return note("     Chromium NOT TESTED, it comes with: npx playwright install chromium")
        }
        // Behind other windows it has to be told to describe its pages. It has two ways of doing so.
        for detail in ["basic", "complete"] {
            await cursor(in: "Chromium, \(detail)", browser, [
                "--use-mock-keychain", "--no-first-run", "--no-default-browser-check", "--user-data-dir=\(folder)/\(detail)",
                "--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding", "--window-size=500,300",
                "--force-renderer-accessibility=\(detail)", "--app=file://\(folder)/page.html",
            ])
        }
    }

    /// The Chromium made for tests. It is nobody's own.
    static var testBrowser: String? {
        let tests = NSHomeDirectory() + "/Library/Caches/ms-playwright"
        return ((try? FileManager.default.contentsOfDirectory(atPath: tests)) ?? []).filter { $0.hasPrefix("chromium-") }.sorted()
            .map { "\(tests)/\($0)/chrome-mac-arm64/Google Chrome for Testing.app" }
            .last { FileManager.default.fileExists(atPath: $0) }
    }

    private static func cursor(in engine: String, _ path: String, _ arguments: [String]) async {
        try? "".write(toFile: folder + "/next.js", atomically: true, encoding: .utf8)
        let how = NSWorkspace.OpenConfiguration()
        (how.createsNewApplicationInstance, how.activates, how.addsToRecentItems, how.arguments) = (true, false, false, arguments)
        guard let running = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: how) else {
            return check("\(engine): opens", false)
        }
        defer { running.forceTerminate() }
        let root = AXUIElementCreateApplication(running.processIdentifier)

        for (number, box) in boxes.enumerated() {
            let html = String(decoding: try! JSONEncoder().encode(box.html), as: UTF8.self)
            try? "show(\(number), \(html))".write(toFile: folder + "/next.js", atomically: true, encoding: .utf8)
            var element: AXUIElement?
            let isShown = await wait(number == 0 ? 10 : 4) {
                guard let window = (value(root, kAXWindowsAttribute) as? [AXUIElement])?.first,
                      (value(window, kAXTitleAttribute) as? String)?.contains("box \(number).") == true else { return false }
                element = textBox(in: window)
                return element != nil
            }
            guard isShown, let element else { return check("\(engine): \(box.name)", false, "not shown") }
            await pause(0.1)
            let previous = TextInserter.characterBeforeCursor(in: element)
            let space = previous.map { TextNormalizer.needsSpace(before: "Can you", after: $0, spacing: true) } ?? false
            check("\(engine): \(box.name)", space == box.space, "behind \(previous.map { $0.debugDescription } ?? "nothing")")
        }
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func textBox(in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
        if ["AXTextField", "AXTextArea"].contains(value(element, kAXRoleAttribute) as? String) { return element }
        guard depth < 14 else { return nil }
        for child in value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            if let box = textBox(in: child, depth: depth + 1) { return box }
        }
        return nil
    }
}
