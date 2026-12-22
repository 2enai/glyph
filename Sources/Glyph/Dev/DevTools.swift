import AppKit
import AVFoundation
import GlyphCore
import SwiftUI

/// Checks that need the real app but not a person: `Glyph --icon`, `--shots`, `--install`, `--simulate`.
@MainActor
enum DevTools {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard args.count >= 2, args[1].hasPrefix("--") else { return false }
        setvbuf(stdout, nil, _IOLBF, 0)
        switch args[1] {
        case "--icon": icon(to: args[2]); exit(0)
        case "--shots": Task { await shots(to: args[2]); exit(0) }
        case "--target": TestTarget.run(folder: args[2])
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
    /// With GLYPH_COLD set every file starts without a loaded model, as after a break.
    private static func simulate(_ files: [String], onScreen: Bool = false) async {
        let prefs = Preferences(domain: "glyph.simulate")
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
            if ProcessInfo.processInfo.environment["GLYPH_COLD"] != nil {
                await controller.service.unload(ifIdleSince: controller.service.idleMark)
            }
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

    /// Renders every page and HUD state off screen.
    private static func shots(to folder: String) async {
        let prefs = Preferences(domain: "glyph.shots")
        prefs.history = [
            HistoryItem(text: "我们定在下周一上线，然后你通知一下 QA。", raw: "我们定在周五上线，啊不对，是下周一上线，然后你通知一下 QA。"),
            HistoryItem(text: "帮我把这个 PR merge 到 main branch，然后 deploy 到 production。"),
        ]
        prefs.corrections = [Correction(heard: "Cod", meant: "QA"), Correction(heard: "克劳德扣的", meant: "Claude Code")]
        let app = AppState(prefs: prefs)
        for dark in [false, true] {
            for page in Page.allCases {
                app.page = page
                let window = SettingsView.window(app: app)
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.setFrameOrigin(CGPoint(x: -4000, y: -4000))
                window.orderFrontRegardless()
                try? await Task.sleep(for: .milliseconds(500))
                capture(window.contentView!, "\(folder)/\(page.rawValue)-\(dark ? "dark" : "light").png")
                window.close()
            }
        }
        let states: [(String, DictationController.Phase, String)] = [
            ("listening", .recording, ""),
            ("live", .recording, "帮我把这个 PR merge 到 main branch"),
            ("copied", .copied, "我们定在下周一上线，然后你通知一下 QA。"),
            ("long", .recording, "然后我会说中文或者英文或者中英夹杂，你去识别这个语音输入。如果已经 focus 在某一个输入框当中，那么就直接把我输入的内容输入进去。如果没有在这个输入框中，那你就复制到粘贴板。然后这个语音输入需要具备 AI 的功能。"),
            ("failed", .failed(L("没听到说话")), ""),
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

    /// The window as the screen shows it. Our own windows need no permission. The function is
    /// hidden from Swift since macOS 15 but still there; without it, draw the view instead.
    static func capture(_ view: NSView, _ path: String) {
        typealias WindowImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let window = view.window, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
           // Only this window, without its shadow, at full resolution.
           let image = unsafeBitCast(symbol, to: WindowImage.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 | 1 << 3) {
            return write(image.takeRetainedValue(), path)
        }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        write(rep.cgImage, path)
    }
}
