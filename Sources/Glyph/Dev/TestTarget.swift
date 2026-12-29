import AppKit
import WebKit

/// A plain window with every kind of thing that can have focus: `Glyph --target <folder>`.
/// With `--page` nothing but the page in that folder, behind everything else.
@MainActor
final class TestTarget: NSObject {
    static var shared: TestTarget?
    private let folder: String
    private let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 520, height: 430), styleMask: [.titled], backing: .buffered, defer: false)
    private let field = NSTextField(), middle = NSTextField(), secure = NSSecureTextField()
    private let text = NSTextView(), readonly = NSTextView()
    private let button = NSButton(title: "按钮", target: nil, action: nil)
    private let web = WKWebView()
    private var focused = "", escapes = 0, controlC = 0
    private var webValues: [String: String] = [:]

    static func run(folder: String) { shared = TestTarget(folder: folder) }

    private init(folder: String) {
        self.folder = folder
        super.init()
        guard !CommandLine.arguments.contains("--page") else {
            showPage()
            return
        }
        NSApp.setActivationPolicy(.regular)
        window.title = "Glyph 自测中，约一分钟，请先别动键盘和鼠标"
        middle.stringValue = "a后"
        readonly.isEditable = false
        readonly.string = "只读"
        web.loadHTMLString("<input id=web value=Hi><div id=rich contenteditable style='border:1px solid;height:30px'>Hi</div>", baseURL: nil)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        for view in [field, middle, secure, text, readonly, button, web] as [NSView] {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalToConstant: 480).isActive = true
            view.heightAnchor.constraint(equalToConstant: view === web ? 110 : 34).isActive = true
        }
        window.contentView = stack
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.escapes += 1; return nil }
            if event.keyCode == 8, event.modifierFlags.contains(.control) { self?.controlC += 1; return nil }
            // There is no menu here, so ⌘V has to be passed on by hand.
            if event.keyCode == 9, event.modifierFlags.contains(.command) {
                NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
                return nil
            }
            return event
        }
        Task {
            while true {
                await step()
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    private func showPage() {
        NSApp.setActivationPolicy(.accessory)
        window.contentView = web
        window.center()
        window.orderBack(nil)
        let place = URL(fileURLWithPath: folder)
        web.loadFileURL(place.appendingPathComponent("page.html"), allowingReadAccessTo: place)
        Task {
            while true {
                if let next = try? String(contentsOfFile: folder + "/next.js", encoding: .utf8) { _ = try? await web.evaluateJavaScript(next + "; 1") }
                window.title = web.title ?? ""
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func step() async {
        if let wanted = try? String(contentsOfFile: folder + "/focus", encoding: .utf8), wanted != focused {
            switch wanted {
            case "field":
                window.makeFirstResponder(field)
                // It selects everything, and new text would replace what is there.
                field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
            case "middle":
                window.makeFirstResponder(middle)
                middle.currentEditor()?.selectedRange = NSRange(location: 1, length: 0)
            case "secure": window.makeFirstResponder(secure)
            case "text": window.makeFirstResponder(text)
            case "readonly": window.makeFirstResponder(readonly)
            case "button": window.makeFirstResponder(button)
            case "web", "rich":
                window.makeFirstResponder(web)
                // The cursor goes behind what is there.
                _ = try? await web.evaluateJavaScript("""
                    (e => { e.focus(); if (e.value) e.setSelectionRange(9, 9); else { getSelection().selectAllChildren(e); getSelection().collapseToEnd() } })(document.getElementById('\(wanted)')); 1
                    """)
            default: window.makeFirstResponder(nil)
            }
            focused = wanted
        }
        for id in ["web", "rich"] {
            let script = "(e => e.value ?? e.innerText)(document.getElementById('\(id)'))"
            if let value = try? await web.evaluateJavaScript(script) as? String { webValues[id] = value }
        }
        let state: [String: Any] = [
            "focus": focused, "escape": escapes, "controlC": controlC, "field": field.stringValue, "middle": middle.stringValue,
            "secure": secure.stringValue, "text": text.string, "readonly": readonly.string,
            "web": webValues["web"] ?? "", "rich": webValues["rich"] ?? "",
        ]
        try? JSONSerialization.data(withJSONObject: state).write(to: URL(fileURLWithPath: folder + "/target.json"), options: .atomic)
    }
}
