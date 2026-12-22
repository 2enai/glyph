import AppKit
import AVFoundation
import GlyphCore
import SwiftUI

/// Checks that need the real app but not a person: `Glyph --icon`, `--shots`, `--check`, `--install`, `--simulate`.
@MainActor
enum DevTools {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard args.count >= 2, args[1].hasPrefix("--") else { return false }
        setvbuf(stdout, nil, _IOLBF, 0)
        switch args[1] {
        case "--icon": icon(to: args[2]); exit(0)
        case "--shots": Task { await shots(to: args[2]); exit(0) }
        case "--check": Task { exit(await clickThrough() ? 0 : 1) }
        case "--install": Task { await install(Array(args.dropFirst(2))); exit(0) }
        case "--simulate": Task { await simulate(Array(args.dropFirst(2))); exit(0) }
        case "--demo": Task { await simulate(Array(args.dropFirst(2)), onScreen: true); exit(0) }
        default: return false
        }
        return true
    }

    /// Downloads and verifies models by id, the same way the settings window does.
    private static func install(_ ids: [String]) async {
        for spec in ModelSpec.all where ids.contains(spec.id) {
            do {
                try await ModelStore().install(spec) { _ in }
                print("\(spec.id) installed: \(ModelStore().isInstalled(spec))")
            } catch { print("\(spec.id) failed: \(error.localizedDescription)") }
        }
    }

    private static func icon(to folder: String) {
        // Always drawn large and scaled down: ink edges break up when drawn at low resolution.
        let full = ImageRenderer(content: AppIcon()).cgImage
        let simple = ImageRenderer(content: AppIcon(small: true)).cgImage
        func shrink(_ image: CGImage?, to pixels: Int) -> CGImage? {
            guard let image, let context = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
            return context.makeImage()
        }
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = size * scale
                write(shrink(pixels <= 64 ? simple : full, to: pixels), "\(folder)/icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png")
            }
        }
    }

    private static func write(_ image: CGImage?, _ path: String) {
        guard let image else { return print("no image for \(path)") }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: path))
    }

    /// Runs whole dictations on audio files, in an isolated settings domain, without
    /// touching the microphone, the clipboard or any other app.
    /// `--demo` also shows the floating window, and saves its frames to GLYPH_FRAMES if set.
    private static func simulate(_ files: [String], onScreen: Bool = false) async {
        let prefs = Preferences(defaults: UserDefaults(suiteName: "glyph.simulate")!)
        prefs.sounds = false
        prefs.keepHistory = false
        if let engine = ProcessInfo.processInfo.environment["GLYPH_ENGINE"].flatMap(EngineChoice.init) { prefs.engine = engine }
        let controller = DictationController(prefs: prefs, store: ModelStore())
        let hud = onScreen ? HUDPanel(controller: controller, prefs: prefs) : nil
        controller.onPhaseChange = { hud?.update(for: $0) }
        if let hud, let folder = ProcessInfo.processInfo.environment["GLYPH_FRAMES"] {
            Task {
                for frame in 0... {
                    if controller.phase != .idle { capture(hud.content, "\(folder)/\(String(format: "%04d", frame)).png") }
                    try? await Task.sleep(for: .milliseconds(66))
                }
            }
        }
        let loading = Date()
        try? await controller.service.warmUp(engine: prefs.engine, appleLocale: prefs.appleLocale)
        if prefs.polish { await controller.service.warmUpPolisher() }
        print(String(format: "models ready in %.1fs", Date().timeIntervalSince(loading)))
        for file in files {
            guard let audio = try? readAudio(file) else { print("cannot read \(file)"); continue }
            var result: String?
            var previews = 0
            var last = ""
            controller.simulatedAudio = audio
            controller.deliverOverride = { result = $0; return .inserted }
            controller.start()
            try? await Task.sleep(for: .milliseconds(100))
            while controller.recorder.count < audio.count {
                if controller.liveText != last { last = controller.liveText; previews += 1 }
                try? await Task.sleep(for: .milliseconds(20))
            }
            let released = Date()
            controller.finish()
            while controller.phase.isBusy { try? await Task.sleep(for: .milliseconds(5)) }
            let wait = Date().timeIntervalSince(released)
            print(String(format: "%@  %.1fs audio, text %.2fs after stop, %d previews", (file as NSString).lastPathComponent,
                         Double(audio.count) / 16_000, wait, previews))
            print("   \(result ?? "\(controller.phase)")")
            while controller.phase != .idle { try? await Task.sleep(for: .milliseconds(20)) }
        }
        UserDefaults.standard.removePersistentDomain(forName: "glyph.simulate")
    }

    static func readAudio(_ path: String) throws -> [Float] {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.processingFormat.sampleRate == 16_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw Problem("need 16 kHz audio") }
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    /// Clicks every row of the settings sidebar and checks that its page opens. Needs to be in
    /// front for about three seconds: a click on a background window only activates it.
    private static func clickThrough() async -> Bool {
        let before = NSWorkspace.shared.frontmostApplication
        defer { before?.activate() }
        let app = AppState(prefs: Preferences(defaults: UserDefaults(suiteName: "glyph.check")!))
        NSApp.setActivationPolicy(.regular)
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(app: app)))
        window.styleMask = AppDelegate.settingsStyle
        window.isReleasedWhenClosed = false
        window.setContentSize(CGSize(width: 780, height: 600))
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(800))
        guard let list = firstTable(in: window.contentView!) else { print("no sidebar"); return false }
        print("in front: \(NSApp.isActive && window.isKeyWindow)")
        var passed = true
        for (row, page) in Array(Page.allCases.enumerated()).reversed() {
            let area = list.convert(list.rect(ofRow: row), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: area.midX, y: area.midY), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: row + 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(300))
            let opened = app.page == page
            passed = passed && opened
            print("\(opened ? "ok  " : "FAIL") click \(page.title), shows \(app.page.title)")
        }
        return passed
    }

    /// Renders every page and HUD state off screen.
    private static func shots(to folder: String) async {
        let prefs = Preferences(defaults: UserDefaults(suiteName: "glyph.shots")!)
        prefs.history = [
            HistoryItem(text: "我们定在下周一上线，然后你通知一下 QA。", raw: "我们定在周五上线，啊不对，是下周一上线，然后你通知一下 QA。"),
            HistoryItem(text: "帮我把这个 PR merge 到 main branch，然后 deploy 到 production。"),
        ]
        let app = AppState(prefs: prefs)
        for dark in [false, true] {
            for page in Page.allCases {
                app.page = page
                let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(app: app)))
                window.setContentSize(CGSize(width: 780, height: 640))
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.setFrameOrigin(CGPoint(x: -4000, y: -4000))
                window.orderFrontRegardless()
                try? await Task.sleep(for: .milliseconds(500))
                if page == .start, let list = firstTable(in: window.contentView!) {
                    print("sidebar rows: \(list.numberOfRows)")
                    capture(list, "\(folder)/sidebar-\(dark ? "dark" : "light").png")
                }
                capture(window.contentView!, "\(folder)/\(page.rawValue)-\(dark ? "dark" : "light").png")
                window.close()
            }
        }
        let states: [(String, DictationController.Phase, String)] = [
            ("listening", .recording, ""),
            ("live", .recording, "帮我把这个 PR merge 到 main branch"),
            ("copied", .copied, "我们定在下周一上线，然后你通知一下 QA。"),
            ("long", .recording, "然后我会说中文或者英文或者中英夹杂，你去识别这个语音输入。如果已经 focus 在某一个输入框当中，那么就直接把我输入的内容输入进去。如果没有在这个输入框中，那你就复制到粘贴板。然后这个语音输入需要具备 AI 的功能。"),
            ("failed", .failed("没听到说话"), ""),
        ]
        for dark in [false, true] { for (name, phase, text) in states {
            app.dictation.stage(phase, text: text)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: HUDPanel.size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = NSHostingView(rootView: HUDView(controller: app.dictation, prefs: prefs).background(Color(white: 0.62)))
            window.setFrameOrigin(CGPoint(x: -4000, y: -4000))
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(500))
            capture(window.contentView!, "\(folder)/hud-\(name)-\(dark ? "dark" : "light").png")
            window.close()
        } }
        UserDefaults.standard.removePersistentDomain(forName: "glyph.shots")
    }

    private static func firstTable(in view: NSView) -> NSTableView? {
        view as? NSTableView ?? view.subviews.lazy.compactMap(firstTable).first
    }

    private static func capture(_ view: NSView, _ path: String) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        write(rep.cgImage, path)
    }
}
