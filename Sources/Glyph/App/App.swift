import AppKit
import GlyphCore
import SwiftUI

@main @MainActor
enum Main {
    static let delegate = AppDelegate(app: SelfTest.makeApp())

    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        if !DevTools.runIfRequested() {
            application.delegate = delegate
            if SelfTest.isRequested { SelfTest.run(delegate) }
        }
        application.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let app: AppState
    private var hud: HUDPanel!
    private(set) var item: NSStatusItem!
    private(set) var window: NSWindow?
    private var previousApp: NSRunningApplication?
    /// Somebody chose the recorder in the menu, and that is closed by now. Says how it went.
    private var isAwaitingRecorder = false

    init(app: AppState) { self.app = app }

    func applicationDidFinishLaunching(_ notification: Notification) {
        hud = HUDPanel(controller: app.dictation, prefs: app.prefs)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = menuBarImage(active: false)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        nameThings()
        app.prefs.onLanguageChange = { [weak self] in self?.nameThings() }

        app.onPhaseChange = { [weak self] phase in
            self?.hud.update(for: phase)
            self?.item.button?.image = menuBarImage(active: phase == .recording)
        }
        // Granting access happens in System Settings, which covers our window. Come back when done.
        app.onAccessibilityGranted = { [weak self] in
            if self?.window?.isVisible == true { self?.bringForward(self?.window) }
        }
        app.bean.onState = { [weak self] in self?.recorderChanged($0) }
        app.startTriggers()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let active = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if active?.processIdentifier != ProcessInfo.processInfo.processIdentifier { self?.previousApp = active }
            }
        }
        if !app.isReady { showSettings(.start) }
        if !SelfTest.isRequested { app.startUpdates() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return false
    }

    /// A normal exit takes MLX apart while a model may still be loading or running on another
    /// thread, and macOS then reports a crash. There is nothing left to clean up, so skip that.
    func applicationWillTerminate(_ notification: Notification) {
        UserDefaults.standard.synchronize()
        _exit(0)
    }

    /// glyph://toggle, start, finish, cancel
    func application(_ application: NSApplication, open urls: [URL]) {
        // `open` without -g brings Glyph forward. Step back so the text lands where the user was.
        if NSApp.isActive, window?.isVisible != true { previousApp?.activate() }
        guard app.prefs.allowsLinks else { return app.dictation.tell(L("链接控制没有打开，在“外接设备”里可以打开")) }
        for url in urls where url.scheme == "glyph" {
            switch url.host() {
            case "toggle": app.dictation.toggle()
            case "start": app.dictation.start()
            case "finish": app.dictation.finish()
            case "cancel": app.dictation.cancel()
            default: break
            }
        }
    }

    // MARK: Windows

    func connectRecorder() {
        switch app.bean.state {
        // It got there while the menu was open.
        case .ready, .searching, .connecting: break
        case .choosing, .free, .waitingForButton: turn(to: .device)
        default:
            isAwaitingRecorder = true
            app.bean.connect()
        }
    }

    private func recorderChanged(_ state: BeanLink.State) {
        guard isAwaitingRecorder, state != .searching, state != .connecting else { return }
        // It goes on by itself once Bluetooth is there.
        isAwaitingRecorder = state == .bluetoothOff
        // A window would take the cursor away from where the text has to go. The menu tells as well.
        guard !app.dictation.phase.isBusy, app.dictation.phase != .copied else { return }
        switch state {
        case .bluetoothOff: app.dictation.tell(L("蓝牙没有打开"))
        case .ready: app.dictation.tell(L("录音豆已连接"))
        case .notFound: app.dictation.tell(L("没找到录音豆。放近一点，或先和手机断开，再连一次"))
        case .off: break
        // The page says what to do next.
        default: turn(to: .device)
        }
    }

    /// In the window that is open already, if there is one.
    func turn(to page: Page) {
        guard let window, window.isVisible || window.isMiniaturized else { return showSettings(page) }
        app.page = page
        window.deminiaturize(nil)
        bringForward(window)
    }

    /// Whatever is being edited in an open window stays.
    func showSettings() {
        app.refreshPermissions()
        guard let window, window.isVisible || window.isMiniaturized else { return showSettings(app.isReady ? .recognition : .start) }
        window.deminiaturize(nil)
        bringForward(window)
    }

    func showSettings(_ page: Page) {
        app.page = page
        window?.delegate = nil
        window?.close()
        // While there is a window, Glyph sits in the Dock and in ⌘Tab like any other app.
        NSApp.setActivationPolicy(.regular)
        let window = SettingsView.window(app: app)
        window.delegate = self
        window.center()
        self.window = window
        bringForward(window)
    }

    func bringForward(_ window: NSWindow?) {
        window?.makeKeyAndOrderFront(nil)
        // Shows the window even if macOS refuses to activate us.
        window?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        // Turning from a menu bar app into a regular one takes a moment, and asking to be active
        // before that is ignored. The window would be visible but swallow the first click.
        Task {
            for _ in 0..<10 {
                NSApp.activate(ignoringOtherApps: true)
                try? await Task.sleep(for: .milliseconds(50))
                if NSApp.isActive { break }
            }
            // It may be closed by now.
            if window?.isVisible == true { window?.makeKeyAndOrderFront(nil) }
        }
    }

    /// Once everything is set up, the menu bar icon is enough.
    func windowWillClose(_ notification: Notification) {
        if app.isReady { NSApp.setActivationPolicy(.accessory) }
        // Its pages look at the permissions every second for as long as they exist.
        window = nil
    }

    /// The text that stays around. Everything else is looked up when it is shown.
    private func nameThings() {
        item.button?.setAccessibilityLabel(L("Glyph 语音输入"))
        NSApp.mainMenu = Self.editMenu()
    }

    /// Without a main menu, ⌘C, ⌘V and ⌘A do nothing in our own text fields.
    private static func editMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenuItem(), edit = NSMenuItem(), file = NSMenuItem()
        app.submenu = NSMenu()
        app.submenu?.addItem(withTitle: L("退出 Glyph"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        file.submenu = NSMenu(title: L("窗口"))
        file.submenu?.addItem(withTitle: L("关闭"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let menu = NSMenu(title: L("编辑"))
        menu.addItem(withTitle: L("撤销"), action: Selector(("undo:")), keyEquivalent: "z")
        menu.addItem(withTitle: L("剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: L("拷贝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: L("粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: L("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.submenu = menu
        main.items = [app, edit, file]
        return main
    }
}
