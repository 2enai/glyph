import AppKit
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case start, recognition, words, device, history, general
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
    var symbol: String {
        switch self {
        case .start: "checklist"
        case .recognition: "waveform"
        case .words: "character.book.closed"
        case .device: "button.programmable"
        case .history: "clock"
        case .general: "gearshape"
        }
    }
}

struct SettingsView: View {
    let app: AppState

    /// A click on the empty part of the sidebar clears the selection. Stay on the page then.
    private var selection: Binding<Page?> {
        Binding { app.page } set: { if let page = $0 { app.page = page } }
    }

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: selection) { page in
                Label(page.title, systemImage: page.symbol)
                    .badge(page == .start && !app.isReady ? Text("待完成") : nil)
            }
            .navigationSplitViewColumnWidth(180)
        } detail: {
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
            .formStyle(.grouped)
            .navigationTitle(app.page.title)
        }
        // Dates and sizes in the language of the interface, not of the system.
        .environment(\.locale, Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en"))
        .frame(minWidth: 720, minHeight: 520)
        .task {
            while !Task.isCancelled {
                app.refreshPermissions()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

// MARK: Shared by the pages

/// What macOS calls its panes. It runs in its own language, which may not be the one Glyph uses.
enum SystemPane {
    private static let chinese: Bool = {
        let languages = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
        return languages?.first?.hasPrefix("zh") == true
    }()
    static let accessibility = chinese ? L("辅助功能") : L("辅助功能 (Accessibility)")
    static let inputMonitoring = chinese ? L("输入监控") : L("输入监控 (Input Monitoring)")
    static let dictation = chinese ? L("键盘 > 听写") : L("键盘 > 听写 (Keyboard > Dictation)")
}

@MainActor func open(_ url: String) { NSWorkspace.shared.open(URL(string: url)!) }
@MainActor func openPrivacy(_ pane: String) {
    open("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(pane)")
}

func row(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(title)
        Text(detail).font(.callout).foregroundStyle(.secondary)
    }
}
