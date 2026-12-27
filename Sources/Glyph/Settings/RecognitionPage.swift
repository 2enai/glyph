import GlyphCore
import SwiftUI

struct RecognitionPage: View {
    let app: AppState
    @Bindable var prefs: Preferences
    @State private var removing: ModelSpec?

    var body: some View {
        Sheet(title: Page.recognition.title) {
            Block(title: "识别引擎") {
                engine(.qwenLarge, "Qwen3-ASR 1.7B", "最准，中英夹杂和专有名词都稳")
                engine(.qwenSmall, "Qwen3-ASR 0.6B", "快一倍，占用更少，偶尔听错英文术语")
                engine(.apple, "苹果系统识别", "不用下载模型，中英夹杂时错得多")
                if let spec = prefs.engine.spec, !app.installed.contains(spec.id) {
                    Line("需要下载模型", app.usableEngine?.spec.map { "下载好以前先用 \($0.id)" }) { DownloadControl(app: app, spec: spec) }
                }
                if prefs.engine == .apple {
                    Choice("主要语言", selection: $prefs.appleLocale, options: [
                        ("zh-CN", L("普通话（可夹英文）")), ("yue-CN", L("粤语")), ("en-US", "English (US)"),
                    ])
                }
            }

            Block(title: "文字") {
                Switch("AI 整理", "去掉口头禅和重复，说错改口时只留最后的说法，补标点", isOn: $prefs.polish)
                if prefs.polish, !app.installed.contains(ModelSpec.polisher.id) {
                    Line("需要下载 Qwen3.5 2B") { DownloadControl(app: app, spec: .polisher) }
                }
                Switch("边说边显示文字", "关掉后，说完文字才出现", isOn: $prefs.livePreview)
            }

            Block(title: "输入习惯") {
                Switch("句末加句号", "关掉后，最后的句号省去，问号和感叹号照留", isOn: $prefs.finalStop)
                Switch("中英文之间加空格", "用 React 写 component", isOn: $prefs.spacing)
            }

            Block(title: "模型文件") {
                ForEach(ModelSpec.all) { spec in
                    Line("\(spec.id)", "\(spec.sizeText)") {
                        if app.installed.contains(spec.id) {
                            Button("删除") { removing = spec }
                        } else {
                            if app.leftovers[spec.id] != nil, app.downloads[spec.id] == nil { Button("删除") { app.remove(spec) } }
                            DownloadControl(app: app, spec: spec)
                        }
                    }
                }
                Choice("下载源", selection: $prefs.downloadSource, options: [
                    (.automatic, L("自动选快的")), (.huggingFace, "Hugging Face"), (.modelScope, "ModelScope"),
                ])
            }
        }
        .confirmationDialog("删除这个模型？", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing) { spec in
            Button("删除模型", role: .destructive) { app.remove(spec) }
        } message: { Text("再用 \($0.id) 要重新下载 \($0.sizeText)。") }
        // Load now, so the first sentence after a change is not the slow one.
        .onChange(of: prefs.engine) { app.dictation.preload() }
        .onChange(of: prefs.appleLocale) { app.dictation.preload() }
        .onChange(of: prefs.polish) { app.dictation.preload() }
    }

    private func engine(_ choice: EngineChoice, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        let isChosen = prefs.engine == choice
        return Button { prefs.engine = choice } label: {
            Line(title, detail) { Mark(size: 17).opacity(isChosen ? 1 : 0) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

extension ModelSpec {
    var sizeText: String { totalSize.formatted(.byteCount(style: .file)) }
}

/// How far a download is, and a button to stop it.
struct ProgressLine: View {
    let progress: Double, label: LocalizedStringKey, button: LocalizedStringKey, stop: () -> Void
    init(_ progress: Double, _ label: LocalizedStringKey, _ button: LocalizedStringKey, stop: @escaping () -> Void) {
        (self.progress, self.label, self.button, self.stop) = (progress, label, button, stop)
    }
    var body: some View {
        HStack(spacing: 10) {
            Capsule().fill(Color.figure.opacity(0.14)).frame(width: 110, height: 2)
                .overlay(alignment: .leading) { Capsule().fill(Color.figure).frame(width: 110 * progress, height: 2) }
                .accessibilityElement().accessibilityLabel(label)
            Text(progress, format: .percent.precision(.fractionLength(0)))
                .font(.system(size: 12)).monospacedDigit().frame(width: 38, alignment: .trailing)
            Button(button, action: stop)
        }
    }
}

struct DownloadControl: View {
    let app: AppState
    let spec: ModelSpec
    var body: some View {
        if let progress = app.downloads[spec.id] {
            ProgressLine(progress, "下载 \(spec.sizeText)", "暂停") { app.cancelDownload(spec) }
        } else {
            VStack(alignment: .trailing, spacing: 5) {
                if let here = app.leftovers[spec.id] {
                    Button("继续下载，还差 \((spec.totalSize - here).formatted(.byteCount(style: .file)))") { app.download(spec) }
                } else {
                    Button("下载 \(spec.sizeText)") { app.download(spec) }
                }
                if let error = app.downloadErrors[spec.id] {
                    Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.trailing)
                }
            }
        }
    }
}
