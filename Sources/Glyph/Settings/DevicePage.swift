import SwiftUI

struct DevicePage: View {
    let app: AppState

    var body: some View {
        Form {
            Section {
                if let device = app.prefs.device {
                    LabeledContent {
                        Button("解除") { app.forgetDevice() }
                    } label: { row("\(device.deviceName)", "\(device.buttonName)") }
                }
                if app.isLearningDevice {
                    LabeledContent {
                        Button("取消") { app.stopLearning() }
                    } label: {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("按一下设备上想用的那个按钮")
                        }
                    }
                } else {
                    Button(app.prefs.device == nil ? "连接一个按钮" : "换一个按钮") { app.learnDevice() }
                }
                if app.deviceNeedsPermission {
                    LabeledContent {
                        Button("打开系统设置") {
                            app.device.requestPermission()
                            openPrivacy("Privacy_ListenEvent")
                        }
                    } label: { row("需要“\(SystemPane.inputMonitoring)”权限", "授权后重新打开 Glyph 才会生效") }
                }
            } header: {
                Text("USB 或蓝牙按钮")
            } footer: {
                Text("脚踏板、小键盘、翻页笔、手柄、桌面按钮都可以。短按开始，再按完成；按住说话，松开完成。如果设备会打出字符，先用它自带的软件把按键改成 F13 到 F19。")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                link("开始或完成", "glyph://toggle")
                link("开始", "glyph://start")
                link("完成", "glyph://finish")
                link("取消", "glyph://cancel")
            } header: {
                Text("Stream Deck、快捷指令、Hammerspoon")
            } footer: {
                Text("让它们打开上面的网址，或在终端运行 open -g glyph://toggle。")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onDisappear { app.stopLearning() }
    }

    private func link(_ title: LocalizedStringKey, _ url: String) -> some View {
        LabeledContent(title) { Text(verbatim: url).font(.body.monospaced()).textSelection(.enabled) }
    }
}
