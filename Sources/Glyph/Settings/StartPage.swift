import AVFoundation
import GlyphCore
import SwiftUI

struct StartPage: View {
    let app: AppState
    @State private var trial = ""
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Inked(ring: .logo, color: scheme == .dark ? .paper : .ink).frame(width: 72, height: 72)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("让声音拥有形状").font(.title2.weight(.semibold))
                        Text("Give voice a shape.").foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                TextField("", text: $trial, prompt: Text("你说的话会出现在这里"), axis: .vertical)
                    .labelsHidden().lineLimit(3...6).textFieldStyle(.plain).font(.title3)
                HStack(spacing: 12) {
                    talkButton
                    Text(talkHint).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
            } header: {
                Text("先试一句")
            }

            Section {
                step(done: app.microphone == .authorized, "麦克风", "听你说话。录音只在内存里，识别完就丢弃。") {
                    if app.microphone == .notDetermined {
                        Button("允许") { Task { await AVCaptureDevice.requestAccess(for: .audio); app.refreshPermissions() } }
                    } else {
                        Button("打开系统设置") { openPrivacy("Privacy_Microphone") }
                    }
                }
                step(done: app.accessibility, "\(SystemPane.accessibility)", "在任何 app 里响应快捷键，并把文字放进输入框。") {
                    Button("打开系统设置") {
                        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
                        AXIsProcessTrustedWithOptions(prompt as CFDictionary)
                        openPrivacy("Privacy_Accessibility")
                    }
                }
                if app.dictationConflict, app.prefs.trigger == .control {
                    step(done: false, "系统听写也在用“按两下 Control”",
                         "双击 Control 会同时弹出两个。在“\(SystemPane.dictation)”里把快捷键改掉，或关闭听写。") {
                        Button("打开键盘设置") {
                            open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Dictation")
                        }
                    }
                }
                if let spec = app.prefs.engine.spec {
                    step(done: app.engineReady, "识别模型", "在这台 Mac 上运行，不联网。") { DownloadControl(app: app, spec: spec) }
                }
            } header: {
                Text(app.isReady ? "在任何 app 里都能用了" : "想在任何 app 里用快捷键，还差这几步")
            }

            Section("快捷键") {
                LabeledContent("开始说话", value: howToStart)
                LabeledContent("说完", value: app.prefs.trigger == .off ? L("再按一次") : L("再按一下 \(app.prefs.trigger.name)"))
                if app.prefs.trigger != .off { LabeledContent("按住说话", value: L("第二下按住不放，松开就完成")) }
                LabeledContent("取消", value: "esc")
            }
        }
    }

    private var howToStart: String {
        switch app.prefs.trigger {
        case .off: L("按外接设备的按钮")
        case .control: L("快速连按两下 control 键（键盘左下角，标着 ⌃）")
        default: L("快速连按两下 \(app.prefs.trigger.name) 键")
        }
    }

    /// Works before any shortcut is set up; macOS asks for the microphone on the first click.
    private var talkButton: some View {
        let phase = app.dictation.phase
        return Button {
            if phase == .recording { app.dictation.finish() } else { app.dictation.start { trial += $0 } }
        } label: {
            Label(phase == .recording ? "说完了" : phase.isBusy ? "正在识别" : "开始说话",
                  systemImage: phase == .recording ? "stop.fill" : "mic.fill")
                .frame(minWidth: 84)
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
        .disabled(!app.engineReady || (phase.isBusy && phase != .recording))
    }

    private var talkHint: String {
        if !app.engineReady { return L("先在下面下载识别模型") }
        return app.dictation.phase == .recording ? L("正在听，说完点一下") : L("点一下，然后说话")
    }

    private func step(done: Bool, _ title: LocalizedStringKey, _ detail: LocalizedStringKey, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(done ? Color.green : Color.secondary)
                .accessibilityLabel(done ? "已完成" : "未完成")
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            if !done { action() }
        }
        .padding(.vertical, 3)
    }
}
