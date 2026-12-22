import AppKit
import AVFoundation
import GlyphCore
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case start, recognition, words, device, history, general
    /// The sidebar selects by id, so this has to be the page itself.
    var id: Self { self }
    var title: String {
        switch self {
        case .start: "开始使用"
        case .recognition: "识别"
        case .words: "常用词"
        case .device: "外接设备"
        case .history: "历史"
        case .general: "通用"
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
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .frame(minWidth: 720, minHeight: 520)
        .task {
            while !Task.isCancelled {
                app.refreshPermissions()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

// MARK: Start

private struct StartPage: View {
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
                step(done: app.accessibility, SystemPane.accessibility, "在任何 app 里响应快捷键，并把文字放进输入框。") {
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
                LabeledContent("说完", value: app.prefs.trigger == .off ? "再按一次" : "再按一下 \(app.prefs.trigger.name)")
                if app.prefs.trigger != .off { LabeledContent("按住说话", value: "第二下按住不放，松开就完成") }
                LabeledContent("取消", value: "esc")
            }
        }
    }

    private var howToStart: String {
        switch app.prefs.trigger {
        case .off: "按外接设备的按钮"
        case .control: "快速连按两下 control 键（键盘左下角，标着 ⌃）"
        default: "快速连按两下 \(app.prefs.trigger.name) 键"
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
        if !app.engineReady { return "先在下面下载识别模型" }
        return app.dictation.phase == .recording ? "正在听，说完点一下" : "点一下，然后说话"
    }

    private func step(done: Bool, _ title: String, _ detail: String, @ViewBuilder action: () -> some View) -> some View {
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

/// What macOS calls its panes in the language it is running in.
private enum SystemPane {
    private static let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
    static let accessibility = chinese ? "辅助功能" : "辅助功能 (Accessibility)"
    static let inputMonitoring = chinese ? "输入监控" : "Input Monitoring"
    static let dictation = chinese ? "键盘 > 听写" : "Keyboard > Dictation"
}

@MainActor private func open(_ url: String) { NSWorkspace.shared.open(URL(string: url)!) }
@MainActor private func openPrivacy(_ pane: String) {
    open("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(pane)")
}

// MARK: Recognition

private struct RecognitionPage: View {
    let app: AppState
    @Bindable var prefs: Preferences

    var body: some View {
        Form {
            Section {
                Picker(selection: $prefs.engine) {
                    row("Qwen3-ASR 1.7B", "最准，中英夹杂和专有名词都稳").tag(EngineChoice.qwenLarge)
                    row("Qwen3-ASR 0.6B", "快一倍，占用更少，偶尔听错英文术语").tag(EngineChoice.qwenSmall)
                    row("苹果系统识别", "不用下载模型，中英夹杂时错得多").tag(EngineChoice.apple)
                } label: { EmptyView() }
                .pickerStyle(.radioGroup).labelsHidden()

                if let spec = prefs.engine.spec, !app.installed.contains(spec.id) {
                    LabeledContent("需要下载模型") { DownloadControl(app: app, spec: spec) }
                }
                if prefs.engine == .apple {
                    Picker("主要语言", selection: $prefs.appleLocale) {
                        Text("普通话（可夹英文）").tag("zh-CN")
                        Text("粤语").tag("yue-CN")
                        Text("English (US)").tag("en-US")
                    }
                }
            } header: { Text("识别引擎") }

            Section {
                Toggle(isOn: $prefs.polish) {
                    row("AI 整理", "去掉口头禅和重复，说错改口时只留最后的说法，补标点")
                }
                if prefs.polish, !app.installed.contains(ModelSpec.polisher.id) {
                    LabeledContent("需要下载 Qwen3.5 2B") { DownloadControl(app: app, spec: .polisher) }
                }
                Toggle(isOn: $prefs.livePreview) { row("边说边显示文字", "关掉后，说完文字才出现") }
                Toggle(isOn: $prefs.spacing) { row("中英文之间加空格", "用 React 写 component") }
            } header: { Text("文字") }

            Section {
                ForEach(ModelSpec.all) { spec in
                    LabeledContent {
                        if app.installed.contains(spec.id) {
                            Button("删除", role: .destructive) { app.remove(spec) }
                        } else {
                            DownloadControl(app: app, spec: spec)
                        }
                    } label: {
                        row(spec.id, spec.totalSize.formatted(.byteCount(style: .file)))
                    }
                }
                Picker("下载源", selection: $prefs.downloadSource) {
                    Text("自动选快的").tag(DownloadSource.automatic)
                    Text("Hugging Face").tag(DownloadSource.huggingFace)
                    Text("ModelScope").tag(DownloadSource.modelScope)
                }
            } header: { Text("模型文件") }
        }
    }
}

private func row(_ title: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(title)
        Text(detail).font(.callout).foregroundStyle(.secondary)
    }
}

private struct DownloadControl: View {
    let app: AppState
    let spec: ModelSpec
    var body: some View {
        if let progress = app.downloads[spec.id] {
            HStack {
                ProgressView(value: progress).frame(width: 110)
                Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 38, alignment: .trailing)
                Button("暂停") { app.cancelDownload(spec) }
            }
        } else {
            VStack(alignment: .trailing, spacing: 3) {
                Button("下载 \(spec.totalSize.formatted(.byteCount(style: .file)))") { app.download(spec) }
                if let error = app.downloadErrors[spec.id] {
                    Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.trailing)
                }
            }
        }
    }
}

// MARK: Words

private struct WordsPage: View {
    @Bindable var prefs: Preferences
    @State private var text = ""

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .font(.body).scrollContentBackground(.hidden).frame(minHeight: 260)
                    .accessibilityLabel("常用词")
            } header: {
                Text("一行一个")
            } footer: {
                Text("人名、产品名、公司名、技术词。AI 听的时候会优先往这些词上靠，比如把“鲲”听对成 Qwen。放最常说错的几十个就够，太多反而会干扰。")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { text = prefs.vocabulary.joined(separator: "\n") }
        .onChange(of: text) {
            prefs.vocabulary = text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }
}

// MARK: Device

private struct DevicePage: View {
    let app: AppState

    var body: some View {
        Form {
            Section {
                if let device = app.prefs.device {
                    LabeledContent {
                        Button("解除") { app.forgetDevice() }
                    } label: { row(device.deviceName, device.buttonName) }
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
                ForEach(["toggle", "start", "finish", "cancel"], id: \.self) { command in
                    LabeledContent(["toggle": "开始或完成", "start": "开始", "finish": "完成", "cancel": "取消"][command]!) {
                        Text("glyph://\(command)").font(.body.monospaced()).textSelection(.enabled)
                    }
                }
            } header: {
                Text("Stream Deck、快捷指令、Hammerspoon")
            } footer: {
                Text("让它们打开上面的网址，或在终端运行 open -g glyph://toggle。")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onDisappear { app.stopLearning() }
    }
}

// MARK: History

private struct HistoryPage: View {
    @Bindable var prefs: Preferences

    var body: some View {
        if prefs.history.isEmpty {
            ContentUnavailableView(
                prefs.keepHistory ? "还没有记录" : "历史已关闭", systemImage: "clock",
                description: Text(prefs.keepHistory ? "说过的话会留在这里，只存在这台 Mac 上。" : "在“通用”里可以打开。"))
        } else {
            List {
                ForEach(prefs.history) { item in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.text).textSelection(.enabled)
                            if let raw = item.raw {
                                Text("原话：\(raw)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Text(item.date, format: .dateTime.month().day().hour().minute())
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Button("复制", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(item.text, forType: .string)
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                    .padding(.vertical, 5)
                }
                .onDelete { prefs.history.remove(atOffsets: $0) }
            }
            .toolbar { Button("清空") { prefs.history = [] } }
        }
    }
}

// MARK: General

private struct GeneralPage: View {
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
