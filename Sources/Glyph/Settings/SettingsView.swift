import AppKit
import GlyphCore
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case start, general, recognition, words, device, history
    /// The sidebar selects by id, so this has to be the page itself.
    var id: Self { self }
    var title: String {
        switch self {
        case .start: L("开始使用")
        case .recognition: L("识别")
        case .words: L("常用词")
        case .device: L("外接设备")
        case .history: L("历史")
        case .general: L("通用")
        }
    }
    /// Every page has its own word in ink. The first one shows the logo instead.
    var ring: InkRing? {
        switch self {
        case .start: nil
        case .recognition: .logogram(3)
        case .words: .logogram(31)
        case .device: .logogram(5)
        case .history: .logogram(8)
        case .general: .logogram(17)
        }
    }
}

struct SettingsView: View {
    let app: AppState

    /// The window every page lives in. The fog reaches under its title bar.
    static func window(app: AppState) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(app: app)))
        window.title = "Glyph"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.setContentSize(CGSize(width: 860, height: 640))
        return window
    }

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(app: app).frame(width: 196)
            Group {
                switch app.page {
                case .start: StartPage(app: app)
                case .recognition: RecognitionPage(app: app, prefs: app.prefs)
                case .words: WordsPage(prefs: app.prefs)
                case .device: DevicePage(app: app)
                case .history: HistoryPage(prefs: app.prefs)
                case .general: GeneralPage(app: app, prefs: app.prefs)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .background(Fog(ring: app.page.ring))
        .foregroundStyle(Color.figure)
        .tint(.figure)
        .buttonStyle(InkButtonStyle())
        .environment(\.locale, app.prefs.interface.locale)
        // Built anew in the other language, including what was looked up with `L`.
        .id(app.prefs.interface)
        .frame(minWidth: 760, minHeight: 540)
        .task {
            while !Task.isCancelled {
                app.refreshPermissions()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

private struct Sidebar: View {
    let app: AppState
    @State private var hovered: Page?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Page.allCases) { page in
                let isOpen = app.page == page
                Button { app.page = page } label: {
                    HStack(spacing: 11) {
                        Mark(size: 13).opacity(isOpen ? 1 : 0)
                        Text(page.title).font(.system(size: 13.5, weight: isOpen ? .medium : .regular))
                        Spacer(minLength: 0)
                        if page == .start, !app.isReady { Text("待完成").font(.system(size: 11)).opacity(0.6) }
                    }
                    .opacity(isOpen ? 1 : hovered == page ? 0.85 : 0.55)
                    .padding(.vertical, 8).padding(.leading, 22).padding(.trailing, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? page : nil }
                .accessibilityAddTraits(isOpen ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.top, 62)
        .focusable().focusEffectDisabled()
        .onMoveCommand { direction in
            let step = direction == .down ? 1 : direction == .up ? -1 : 0
            let pages = Page.allCases, next = pages.firstIndex(of: app.page)! + step
            if pages.indices.contains(next) { app.page = pages[next] }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("设置…")
    }
}

// MARK: Shared by the pages

/// What macOS calls its panes. It runs in its own language, which may not be the one Glyph uses.
enum SystemPane {
    private static let chinese: Bool = {
        let languages = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
        return languages?.first?.hasPrefix("zh") == true
    }()
    static var accessibility: String { chinese ? L("辅助功能") : L("辅助功能 (Accessibility)") }
    static var inputMonitoring: String { chinese ? L("输入监控") : L("输入监控 (Input Monitoring)") }
    static var bluetooth: String { chinese ? L("蓝牙") : L("蓝牙 (Bluetooth)") }
    static var dictation: String { chinese ? L("键盘 > 听写") : L("键盘 > 听写 (Keyboard > Dictation)") }
    static var fnKey: String {
        chinese ? L("键盘 > 按下🌐︎键时 > 不执行任何操作") : L("键盘 > 按下🌐︎键时 (Keyboard > Press 🌐︎ key to > Do Nothing)")
    }
}

@MainActor func open(_ url: String) { NSWorkspace.shared.open(URL(string: url)!) }
@MainActor func openPrivacy(_ pane: String) {
    open("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(pane)")
}
