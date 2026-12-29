import AVFoundation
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
                Choices("快捷键", selection: $prefs.triggers, options: TriggerKey.allCases.map { ($0, $0.title) },
                        summary: prefs.keys.isEmpty ? L("不用键盘触发") : prefs.keys.map(\.name).joined(separator: L("、")))
                    .onChange(of: [prefs.triggers, prefs.oneTapKeys]) { app.triggersChanged() }
                ForEach(prefs.keys.filter(\.canTapOnce), id: \.self) { key in
                    Choice("\(key.name) 按几下开始", selection: $prefs.oneTapKeys[contains: key], options: [(true, L("一下，按住也行")), (false, L("两下"))])
                }
                if app.isFnShared {
                    Line("macOS 也在用 Fn 键", "按一下还会切换输入法或弹出表情。到系统设置里关掉：\(SystemPane.fnKey)") {
                        Button("打开键盘设置") { open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension") }
                    }
                }
                // One that is not connected is not in use either, but stays chosen for when it is back.
                Choice("麦克风", selection: Binding { microphones.first { $0.id == prefs.microphoneUID }?.id } set: { prefs.microphoneUID = $0 },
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
                Line("Glyph \(app.updater.version)", updateDetail) { updateControl }
                Switch("自动检查新版本", "每天问一次 GitHub。更新要你点了才会装", isOn: $prefs.checksForUpdates)
                    .onChange(of: prefs.checksForUpdates) { app.updater.checkDaily(prefs.checksForUpdates) }
            }
        }
        .onAppear { login = app.launchesAtLogin; listMicrophones() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in listMicrophones() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in listMicrophones() }
    }

    private func listMicrophones() { microphones = AudioDevices.inputs(keeping: prefs.microphoneUID) }

    private var updateDetail: LocalizedStringKey? {
        switch app.updater.state {
        case .failed(let why): "\(why)"
        case .downloading: "下载完会自己重新打开"
        case .current: "已经是最新版本"
        default: app.updater.newer.map { "\($0.version) 可以更新了" }
        }
    }

    @ViewBuilder private var updateControl: some View {
        let updater = app.updater
        if case .downloading(let part) = updater.state {
            ProgressLine(part, "下载 Glyph", "取消") { updater.cancel() }
        } else if updater.newer != nil {
            HStack(spacing: 10) {
                Button("看看改了什么") { NSWorkspace.shared.open(Updater.page) }
                Button(updater.canReplace ? "更新" : "去下载") { updater.update() }
            }
        } else {
            Button("检查更新") { Task { await updater.check() } }.disabled(updater.state == .checking)
        }
    }
}
