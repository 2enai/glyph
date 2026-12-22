import SwiftUI

struct DevicePage: View {
    let app: AppState

    var body: some View {
        Sheet(title: Page.device.title) {
            Block(title: "USB 或蓝牙按钮", note: "脚踏板、小键盘、翻页笔、手柄、桌面按钮都可以。短按开始，再按完成；按住说话，松开完成。如果设备会打出字符，先用它自带的软件把按键改成 F13 到 F19。") {
                if let device = app.prefs.device {
                    Line("\(device.deviceName)", "\(device.buttonName)") { Button("解除") { app.forgetDevice() } }
                }
                if app.isLearningDevice {
                    HStack(spacing: 12) {
                        Mark(closed: false, size: 17)
                        Line("按一下设备上想用的那个按钮") { Button("取消") { app.stopLearning() } }
                    }
                } else {
                    Button(app.prefs.device == nil ? "连接一个按钮" : "换一个按钮") { app.learnDevice() }
                }
                if app.deviceNeedsPermission {
                    Line("需要“\(SystemPane.inputMonitoring)”权限", "授权后重新打开 Glyph 才会生效") {
                        Button("打开系统设置") {
                            app.device.requestPermission()
                            openPrivacy("Privacy_ListenEvent")
                        }
                    }
                }
            }

            Block(title: "Stream Deck、快捷指令、Hammerspoon", note: "让它们打开上面的网址，或在终端运行 open -g glyph://toggle。") {
                link("开始或完成", "glyph://toggle")
                link("开始", "glyph://start")
                link("完成", "glyph://finish")
                link("取消", "glyph://cancel")
            }
        }
        .onDisappear { app.stopLearning() }
    }

    private func link(_ title: LocalizedStringKey, _ url: String) -> some View {
        Line(title) { Text(verbatim: url).font(.system(size: 12.5).monospaced()).opacity(0.7).textSelection(.enabled) }
    }
}
