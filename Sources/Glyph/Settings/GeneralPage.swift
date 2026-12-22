import SwiftUI

struct GeneralPage: View {
    let app: AppState
    @Bindable var prefs: Preferences
    @State private var login = false
    @State private var microphones: [AudioDevices.Device] = []

    var body: some View {
        Form {
            Section {
                Picker("双击这个键开始", selection: $prefs.trigger) {
                    ForEach(TriggerKey.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .onChange(of: prefs.trigger) { app.triggerKeyChanged() }
                Picker("麦克风", selection: $prefs.microphoneUID) {
                    Text("跟随系统").tag(String?.none)
                    ForEach(microphones) { Text($0.name).tag(String?.some($0.id)) }
                }
            }
            Section {
                Toggle("登录时启动", isOn: $login).onChange(of: login) { app.launchesAtLogin = login }
                Toggle("开始和结束时播放提示音", isOn: $prefs.sounds)
                Toggle(isOn: $prefs.keepHistory) { row("保留历史", "最近 100 条，只存在这台 Mac 上。关闭会清空") }
            }
        }
        .onAppear { login = app.launchesAtLogin; microphones = AudioDevices.inputs() }
    }
}
