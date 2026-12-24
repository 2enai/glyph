import SwiftUI

struct DevicePage: View {
    let app: AppState

    var body: some View {
        @Bindable var prefs = app.prefs
        Sheet(title: Page.device.title) {
            BeanBlock(app: app)

            Block(title: "USB 或蓝牙按钮", note: "脚踏板、小键盘、翻页笔、手柄、桌面按钮都可以。短按开始，再按完成；按住说话，松开完成。如果设备会打出字符，先用它自带的软件把按键改成 F13 到 F19。") {
                if let device = app.prefs.device {
                    Line("\(device.deviceName)", "\(device.buttonName)") { Button("解除") { app.forgetDevice() } }
                }
                if app.isLearningDevice {
                    HStack(spacing: 12) {
                        Mark(closed: false, size: 17)
                        Line("按一下设备上想用的那个按钮", app.isKeyTaken ? "刚才那个键平时要用来打字或配合快捷键，换一个，或者先把它改成 F13 到 F19" : nil) { Button("取消") { app.stopLearning() } }
                    }
                } else {
                    Button(app.prefs.device == nil ? "连接一个按钮" : "换一个按钮") { app.learnDevice() }
                }
                if app.deviceNeedsPermission {
                    Line("需要“\(SystemPane.inputMonitoring)”权限", "授权后重新打开 Glyph 才会生效。如果开关已经开着，用 − 移除 Glyph，再加回来。") {
                        Button("打开系统设置") {
                            app.device.requestPermission()
                            openPrivacy("Privacy_ListenEvent")
                        }
                    }
                }
            }

            Block(title: "Stream Deck、快捷指令、Hammerspoon", note: "打开后，别的 app 可以用链接让 Glyph 开始录音，网页在浏览器问过你之后也可以。在终端里用 open -g glyph://toggle。") {
                Switch("允许用链接控制", isOn: $prefs.allowsLinks)
                if prefs.allowsLinks {
                    link("开始或完成", "glyph://toggle")
                    link("开始", "glyph://start")
                    link("完成", "glyph://finish")
                    link("取消", "glyph://cancel")
                }
            }
        }
        .onDisappear { app.stopLearning() }
    }

    private func link(_ title: LocalizedStringKey, _ url: String) -> some View {
        Line(title) { Text(verbatim: url).font(.system(size: 12.5).monospaced()).opacity(0.7).textSelection(.enabled) }
    }
}

/// The wireless recorder, one line for whatever it needs next.
private struct BeanBlock: View {
    let app: AppState
    private var bean: BeanLink { app.bean }
    @State private var isReleasing = false

    var body: some View {
        Block(title: "安克录音豆", note: "按一下录音豆开始说，再按一下，字就出现在光标处。录音仍留在录音豆里。Glyph 不会自己去连，要用时在这里或菜单栏里点一下。它一次只能连一台设备，连着这台 Mac 时手机用不了它。") {
            switch bean.state {
            case .off:
                Line("用录音豆说话", "soundcore Work，飞书版也可以") { Button("连接录音豆") { bean.connect() } }
            case .searching:
                waiting("正在找录音豆", "把它放近一点。它连着手机时，这里找不到它")
            case .connecting:
                waiting("正在连接录音豆")
            case .notFound:
                Line("没找到录音豆", "把它放近一点。它连着手机时，这里找不到它") { Button("再试一次") { bean.connect() } }
            case .choosing:
                ForEach(bean.found) { one in Line("\(one.name)") { Button("连接") { bean.choose(one) } } }
                Line("附近有好几颗，离得最近的排在最前") { Button("取消") { bean.disconnect() } }
            case .taken:
                Line("它绑着别的账号，比如飞书", "这个固件只认一个主人。先在飞书里确认录音都同步好了，再解绑，然后回来连接。解绑会清空录音豆里的录音") {
                    Button("再试一次") { bean.connect() }
                }
            case .free:
                Line("让录音豆认这台 Mac", "先把它放回充电盒，点绑定，再按一下充电盒上的键") {
                    HStack { Button("取消") { bean.disconnect() }; Button("绑定") { bean.claim() } }
                }
            case .waitingForButton:
                waiting("按一下充电盒上的键", "一分钟内按下就绑定好了")
            case .ready:
                let battery = "\(bean.info?.battery ?? 0)%", firmware = bean.info?.firmware ?? "", serial = bean.info?.serial.uppercased() ?? ""
                Line("录音豆已连接", "电量约 \(battery)，固件 \(firmware)，序列号 \(serial)") { Button("断开") { bean.disconnect() } }
                if bean.record?.ownership != nil {
                    Line("还给飞书", "解除和这台 Mac 的绑定，之后可以在飞书里重新绑定") { Button("解绑") { isReleasing = true } }
                }
            case .notAllowed:
                Line("需要“\(SystemPane.bluetooth)”权限") { Button("打开系统设置") { openPrivacy("Privacy_Bluetooth") } }
            case .bluetoothOff:
                Line("蓝牙没有打开") { Button("取消") { bean.disconnect() } }
            }
        }
        .confirmationDialog("解除绑定？", isPresented: $isReleasing) {
            Button("解绑", role: .destructive) { bean.release() }
        } message: { warning }
    }

    private var warning: some View { Text("录音豆里的录音可能会被清空，而且找不回来。先确认重要的录音已经导出。") }

    private func waiting(_ title: LocalizedStringKey, _ detail: LocalizedStringKey? = nil) -> some View {
        HStack(spacing: 12) {
            Mark(closed: false, size: 17)
            Line(title, detail) { Button("取消") { bean.disconnect() } }
        }
    }
}
