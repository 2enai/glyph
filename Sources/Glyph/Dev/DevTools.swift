import AppKit
import Carbon.HIToolbox
import AVFoundation
import GlyphCore
import SwiftUI

/// Checks that need the real app but not a person: `Glyph --icon`, `--shots`, `--install`, `--simulate`, `--demo`.
@MainActor
enum DevTools {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard args.count >= 2, args[1].hasPrefix("--") else { return false }
        setvbuf(stdout, nil, _IOLBF, 0)
        switch args[1] {
        case "--icon": icon(to: args[2]); exit(0)
        case "--shots": Task { await args.count > 3 && args[3] == "recorder" ? recorderShots(to: args[2]) : shots(to: args[2]); exit(0) }
        case "--target": TestTarget.run(folder: args[2])
        case "--install": Task { await install(Array(args.dropFirst(2))); exit(0) }
        case "--simulate": Task { await simulate(Array(args.dropFirst(2))); exit(0) }
        case "--version": print(Updater().version); exit(0)
        case "--hide-keys": EnableSecureEventInput(); sleep(40); exit(0)
        case "--demo": Task { await demo(Array(args.dropFirst(3)), to: args[2]); exit(0) }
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
    /// With GLYPH_COLD set every file starts without a loaded model, as after a break.
    private static func simulate(_ files: [String]) async {
        let prefs = Preferences(domain: "glyph.simulate")
        prefs.sounds = false
        prefs.keepHistory = false
        if let engine = ProcessInfo.processInfo.environment["GLYPH_ENGINE"].flatMap(EngineChoice.init) { prefs.engine = engine }
        let controller = DictationController(prefs: prefs, store: ModelStore())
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

    /// Films the animation in the README: real dictations with their real timing, into a note that
    /// is drawn off screen. Saves the frames and `frames.txt` for ffmpeg, see scripts/demo.sh.
    private static func demo(_ files: [String], to folder: String) async {
        let prefs = Preferences(domain: "glyph.demo")
        prefs.sounds = false
        prefs.keepHistory = false
        if let engine = ProcessInfo.processInfo.environment["GLYPH_ENGINE"].flatMap(EngineChoice.init) { prefs.engine = engine }
        let controller = DictationController(prefs: prefs, store: ModelStore())
        do { try await controller.service.warmUp(engine: prefs.engine, appleLocale: prefs.appleLocale) } catch {
            print("cannot load \(prefs.engine): \(error.localizedDescription)")
            exit(1)
        }
        await controller.service.warmUpPolisher()
        let scene = DemoScene(controller: controller, prefs: prefs)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: DemoView.size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: DemoView(scene: scene))
        window.setFrameOrigin(CGPoint(x: -4000, y: -4000))
        window.orderFrontRegardless()
        func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        await pause(0.5)

        let camera = Task {
            var list = "", last = Date()
            for frame in 0... {
                if Task.isCancelled { break }
                let name = String(format: "%04d.png", frame)
                capture(window.contentView!, "\(folder)/\(name)")
                try? await Task.sleep(for: .milliseconds(50))
                list += String(format: "file '%@'\nduration %.3f\n", name, Date().timeIntervalSince(last))
                last = Date()
            }
            try? list.write(toFile: "\(folder)/frames.txt", atomically: true, encoding: .utf8)
        }
        for file in files {
            guard let audio = try? readAudio(file) else { print("cannot read \(file)"); continue }
            controller.simulatedAudio = audio
            controller.deliverOverride = { scene.note += (scene.note.isEmpty ? "" : "\n") + $0; return .inserted }
            await pause(0.8)
            scene.keys = 2
            await pause(0.5)
            controller.start()
            await pause(0.6)
            scene.keys = 0
            while controller.recorder.count < audio.count { await pause(0.02) }
            scene.keys = 1
            controller.finish()
            while controller.phase.isBusy { await pause(0.01) }
            print(scene.note)
            await pause(0.4)
            scene.keys = 0
            await pause(1.4)
        }
        camera.cancel()
        await camera.value
        UserDefaults.standard.removePersistentDomain(forName: "glyph.demo")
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
        prefs.triggers = [.control, .fn]
        app.triggersChanged()
        for page in [Page.start, .general] {
            app.page = page
            let window = SettingsView.window(app: app)
            window.setFrameOrigin(CGPoint(x: -4000, y: -4000))
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(500))
            capture(window.contentView!, "\(folder)/\(page.rawValue)-fn.png")
            window.close()
        }
        prefs.triggers = [.control]
        let release = Release(Data(#"{"tag_name": "v9.0", "assets": [{"name": "Glyph-9.0.zip", "size": 1, "browser_download_url": "https://example.com"}]}"#.utf8))
        for (name, offered, state) in [("offered", release, Updater.State.idle), ("loading", release, .downloading(0.43)), ("current", nil, .current),
                                       ("refused", release, .failed(Updater.Failure.signature.localizedDescription))] {
            app.updater.offer(offered, state)
            app.page = .general
            let window = SettingsView.window(app: app)
            window.setFrameOrigin(CGPoint(x: -4000, y: -4000))
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(500))
            capture(window.contentView!, "\(folder)/general-\(name).png")
            window.close()
        }
        app.updater.offer(nil)
        // Somebody new, who stopped a download midway.
        let store = ModelStore(root: URL(fileURLWithPath: folder + "/models")), half = store.directory(.asrLarge).appending(path: "model.safetensors.partial")
        try? FileManager.default.createDirectory(at: store.directory(.asrLarge), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: half.path, contents: nil)
        try? FileHandle(forWritingTo: half).truncate(atOffset: 1_500_000_000)
        let fresh = AppState(prefs: prefs, store: store)
        for page in [Page.start, .recognition] {
            fresh.page = page
            let window = SettingsView.window(app: fresh)
            window.setFrameOrigin(CGPoint(x: -4000, y: -4000))
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(500))
            capture(window.contentView!, "\(folder)/\(page.rawValue)-new.png")
            window.close()
        }
        try? FileManager.default.removeItem(at: store.root)
        let states: [(String, DictationController.Phase, String)] = [
            ("listening", .recording, ""),
            ("live", .recording, "帮我把这个 PR merge 到 main branch"),
            ("copied", .copied, "我们定在下周一上线，然后你通知一下 QA。"),
            ("long", .recording, "这个页面我看了一下，首屏加载还是有点慢，你先把 hero 那张图压缩一下，然后列表改成 lazy load。另外 Safari 上那个 sticky header 会抖，你也顺便查一下是什么原因，修好以后截图发到群里，我们下午一起过一遍。"),
            ("failed", .failed(L("没听到说话")), ""),
            ("standin", .notice(L("\("USB Microphone") 没有声音，这次用了 \("MacBook Pro Microphone")")), ""),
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
        await menuShots(to: folder, app: app)
        UserDefaults.standard.removePersistentDomain(forName: "glyph.shots")
    }

    /// `--shots <folder> recorder`: what the settings say while a recorder is being connected.
    private static func recorderShots(to folder: String) async {
        let app = AppState(prefs: Preferences(domain: "glyph.shots"))
        app.page = .device
        let states: [(String, BeanLink.State)] = [
            ("off", .off), ("searching", .searching), ("missing", .notFound), ("taken", .taken), ("free", .free), ("button", .waitingForButton), ("ready", .ready),
        ]
        for (name, state) in states {
            app.bean.stage(state, .init(firmware: "05.00", serial: "0123456789abcdef", battery: 80, isRecording: false))
            let window = SettingsView.window(app: app)
            window.setFrameOrigin(CGPoint(x: -4000, y: -4000))
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(500))
            capture(window.contentView!, "\(folder)/recorder-\(name).png")
            window.close()
        }
        UserDefaults.standard.removePersistentDomain(forName: "glyph.shots")
    }

    /// Opens the menu bar menu and those inside it for a moment, in front of everything.
    private static func menuShots(to folder: String, app: AppState) async {
        let delegate = AppDelegate(app: app)
        app.dictation.stage(.idle, cancelled: "明天的 meeting 改到下午三点，你跟 design team 说一声。")
        app.prefs.history += [
            "Can you rename the staging branch before lunch?", "这个按钮的圆角再小一点，hover 的颜色也太深了。", "Let’s move the standup to 10:30.",
            "把昨天的数据导出来，发一份给 finance。", "Looks good, ship it.", "新的 icon 我看过了，可以。",
        ].map { HistoryItem(text: $0) }
        func shoot(_ menu: NSMenu, _ name: String) {
            let picture = Timer(timeInterval: 0.4, repeats: false) { _ in
                MainActor.assumeIsolated {
                    if let window = NSApp.windows.first(where: { $0.isVisible && $0.level == .popUpMenu }), let view = window.contentView {
                        capture(view, "\(folder)/\(name).png")
                    } else { print("no menu window among \(NSApp.windows.map { "\(type(of: $0)) \($0.level.rawValue)" })") }
                    menu.cancelTrackingWithoutAnimation()
                }
            }
            RunLoop.main.add(picture, forMode: .common)
            menu.popUp(positioning: nil, at: NSPoint(x: 300, y: 700), in: nil)
        }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let menu = NSMenu()
            delegate.menuNeedsUpdate(menu)
            shoot(menu, "menu-\(dark ? "dark" : "light")")
            for item in menu.items where !dark { if let inner = item.submenu { shoot(inner, "menu-\(item.identifier!.rawValue)") } }
        }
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

@MainActor @Observable
private final class DemoScene {
    let controller: DictationController, prefs: Preferences
    var note = ""
    /// How many times Control was just pressed.
    var keys = 0
    init(controller: DictationController, prefs: Preferences) { (self.controller, self.prefs) = (controller, prefs) }
}

private struct DemoView: View {
    static let size = CGSize(width: 640, height: 280)
    let scene: DemoScene

    var body: some View {
        ZStack(alignment: .bottom) {
            Color(red: 0.86, green: 0.87, blue: 0.88)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) { ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.ink.opacity(0.14)).frame(width: 10, height: 10) } }
                    .padding(12)
                (Text(verbatim: scene.note) + Text(verbatim: "|").foregroundStyle(.blue)).font(.system(size: 17)).lineSpacing(9)
                    .padding(.horizontal, 22).padding(.top, 6)
                Spacer(minLength: 0)
            }
            .frame(width: 560, height: 142, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white))
            .frame(maxHeight: .infinity, alignment: .top).padding(.top, 24)
            HStack(spacing: 6) {
                ForEach(0..<scene.keys, id: \.self) { _ in
                    Text(verbatim: "control ⌃").font(.system(size: 12, weight: .medium)).padding(.horizontal, 9).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white))
                }
            }
            .padding(.bottom, 70)
            HUDView(controller: scene.controller, prefs: scene.prefs)
        }
        .foregroundStyle(Color.ink)
        .frame(width: Self.size.width, height: Self.size.height)
    }
}
