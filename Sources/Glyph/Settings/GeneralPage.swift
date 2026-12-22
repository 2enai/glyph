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
                Choice("双击这个键开始", selection: $prefs.trigger, options: TriggerKey.allCases.map { ($0, $0.title) })
                    .onChange(of: prefs.trigger) { app.triggerKeyChanged() }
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
        }
        .onAppear { login = app.launchesAtLogin; microphones = AudioDevices.inputs() }
    }
}
