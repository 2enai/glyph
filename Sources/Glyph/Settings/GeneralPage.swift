import GlyphCore
import SwiftUI

struct GeneralPage: View {
    let app: AppState
    @Bindable var prefs: Preferences
    @State private var login = false
    @State private var microphones: [AudioDevices.Device] = []

    var body: some View {
        Sheet(title: Page.general.title) {
            Block {
                Choice("快捷键", selection: $prefs.trigger, options: TriggerKey.allCases.map { ($0, $0.title) })
                    .onChange(of: prefs.trigger) { app.triggerKeyChanged() }
                if prefs.trigger.canTapOnce {
                    Choice("按几下开始", selection: $prefs.tapsOnce, options: [(true, L("一下，按住也行")), (false, L("两下"))])
                        .onChange(of: prefs.tapsOnce) { app.triggerKeyChanged() }
                }
                if app.isFnShared {
                    Line("macOS 也在用 Fn 键", "按一下还会切换输入法或弹出表情。到系统设置里关掉：\(SystemPane.fnKey)") {
                        Button("打开键盘设置") { open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension") }
                    }
                }
                Choice("麦克风", selection: $prefs.microphoneUID,
                       options: [(nil, L("跟随系统"))] + microphones.map { ($0.id, $0.name) })
            }
            Block {
                Choice("界面语言", selection: $prefs.language,
                       options: [(nil, L("跟随系统"))] + Language.allCases.map { ($0, $0.name) })
                Switch("登录时启动", isOn: $login).onChange(of: login) { app.launchesAtLogin = login }
                Switch("开始和结束时播放提示音", isOn: $prefs.sounds)
                Switch("保留历史", "最近 100 条，只存在这台 Mac 上。关闭会清空", isOn: $prefs.keepHistory)
            }
            Block {
                Line("Glyph \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")", "Glyph 自己不会联网检查更新") {
                    Button("在 GitHub 上看新版本") { open("https://github.com/2enai/glyph/releases/latest") }
                }
            }
        }
        .onAppear { login = app.launchesAtLogin; microphones = AudioDevices.inputs() }
    }
}
