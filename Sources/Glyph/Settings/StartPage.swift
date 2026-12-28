import AVFoundation
import GlyphCore
import SwiftUI

struct StartPage: View {
    let app: AppState
    @State private var trial = ""
    @FocusState private var isEditing: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                talkRing
                TextField("", text: $trial, axis: .vertical)
                    .labelsHidden().textFieldStyle(.plain).focused($isEditing)
                    .font(.system(size: 18, weight: .light)).multilineTextAlignment(.center).lineLimit(1...5)
                    .background {
                        if trial.isEmpty { Text("你说的话会出现在这里").font(.system(size: 18, weight: .light)).opacity(0.32) }
                    }
                    .frame(maxWidth: 440).padding(.top, 6)
                if app.isReady {
                    shortcuts.padding(.top, 44)
                    if app.prefs.polish, !app.installed.contains(ModelSpec.polisher.id) { polisher.padding(.top, 36) }
                } else { steps.padding(.top, 40) }
            }
            .frame(maxWidth: 520)
            .padding(EdgeInsets(top: 34, leading: 30, bottom: 40, trailing: 44))
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
    }

    /// The ring is the button, and the logo with the name in it. Works before any shortcut is set up; macOS asks for the microphone
    /// on the first click.
    private var talkRing: some View {
        let phase = app.dictation.phase
        let state: LocalizedStringKey? = phase == .recording ? "说完了" : phase.isBusy ? "正在识别" : nil
        return Button {
            if phase == .recording { app.dictation.finish() } else { app.dictation.start { trial += $0 } }
        } label: {
            ZStack {
                Inked(ring: .logo, color: .figure).frame(width: 330, height: 330)
                VStack(spacing: 7) {
                    if let state {
                        Text(state).font(.system(size: 21, weight: .light))
                    } else {
                        // Kerning also follows the last letter, so the start gets the same.
                        Text(verbatim: "GLYPH").font(.custom("Avenir-Light", fixedSize: 29)).kerning(11).padding(.leading, 11)
                    }
                    Text(talkHint).font(.system(size: 12)).opacity(0.55)
                        .multilineTextAlignment(.center).frame(maxWidth: 150)
                }
            }
            .frame(width: 330, height: 292)
            .contentShape(Circle().inset(by: 24))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state ?? "开始说话").accessibilityHint(talkHint)
        .disabled(!app.engineReady || (phase.isBusy && phase != .recording))
    }

    private var talkHint: String {
        if !app.engineReady { return app.modelProgress.map(DictationController.downloading) ?? L("先在下面下载识别模型") }
        return app.dictation.phase == .recording ? L("正在听，说完点一下") : L("点一下，然后说话")
    }

    // MARK: Ready

    private var shortcuts: some View {
        VStack(spacing: 18) {
            Text("在任何 app 里都能用了").font(.system(size: 12)).opacity(0.55)
            HStack(alignment: .top, spacing: 0) {
                let keys = app.prefs.keys, once = keys.filter(app.prefs.startsWithOneTap), twice = keys.filter { !once.contains($0) }
                let one = TriggerKey.names(once), two = TriggerKey.names(twice)
                if keys.isEmpty {
                    shortcut("开始说话", L("按外接设备的按钮"))
                    shortcut("说完", L("再按一次"))
                } else {
                    shortcut("开始说话", twice.isEmpty ? L("按一下 \(one)") : L("连按两下 \(two)") + (once.isEmpty ? "" : "\n" + L("或按一下 \(one)")))
                    shortcut("说完", L("再按一下 \(TriggerKey.names(keys))"))
                    shortcut("按住说话", once.isEmpty ? L("第二下按住，松开完成") : twice.isEmpty ? L("按住不放，松开完成") : L("按住 \(one)，松开完成"))
                }
                shortcut("取消", "esc")
            }
            Button("换一个快捷键") { app.page = .general }
        }
    }

    /// Not needed to begin with, but tidying is on and does nothing without it.
    private var polisher: some View {
        Block {
            Line("AI 整理", "去掉口头禅和重复，说错改口时只留最后的说法，补标点") { DownloadControl(app: app, spec: .polisher) }
        }
    }

    private func shortcut(_ title: LocalizedStringKey, _ how: String) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.system(size: 13))
            Text(how).font(.system(size: 12)).opacity(0.55).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Not ready yet

    private var steps: some View {
        Block(title: "想在任何 app 里用快捷键，还差这几步") {
            step(done: app.microphone == .authorized, "麦克风", "听你说话。录音只在内存里，识别完就丢弃。") {
                if app.microphone == .notDetermined {
                    Button("允许") { Task { await AVCaptureDevice.requestAccess(for: .audio); app.refreshPermissions() } }
                } else {
                    Button("打开系统设置") { openPrivacy("Privacy_Microphone") }
                }
            }
            // After an update macOS shows the old permission, which no longer counts. Whoever updates has a model.
            step(done: app.accessibility, "\(SystemPane.accessibility)", app.engineReady && !app.accessibility
                 ? "在任何 app 里响应快捷键，并把文字放进输入框。如果开关已经开着，用 − 移除 Glyph，再加回来。"
                 : "在任何 app 里响应快捷键，并把文字放进输入框。") {
                Button("打开系统设置") {
                    let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
                    AXIsProcessTrustedWithOptions(prompt as CFDictionary)
                    openPrivacy("Privacy_Accessibility")
                }
            }
            if let key = app.dictationConflict {
                step(done: false, "系统听写也在用 \(key.name) 键",
                     "按下去会同时弹出两个。在“\(SystemPane.dictation)”里把快捷键改掉，或关闭听写。") {
                    Button("打开键盘设置") {
                        open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Dictation")
                    }
                }
            }
            if let spec = app.prefs.engine.spec {
                step(done: app.engineReady, "识别模型", "在这台 Mac 上运行，不联网。") { DownloadControl(app: app, spec: spec) }
            }
        }
    }

    /// A closed ring is done, an open one is waiting.
    private func step(
        done: Bool, _ title: LocalizedStringKey, _ detail: LocalizedStringKey, @ViewBuilder action: () -> some View
    ) -> some View {
        HStack(spacing: 14) {
            Mark(closed: done, size: 17).accessibilityElement().accessibilityLabel(done ? "已完成" : "未完成")
            Line(title, detail) { if !done { action() } }
        }
    }
}
