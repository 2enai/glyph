import GlyphCore
import SwiftUI

struct RecognitionPage: View {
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
                        row("\(spec.id)", "\(spec.sizeText)")
                    }
                }
                Picker("下载源", selection: $prefs.downloadSource) {
                    Text("自动选快的").tag(DownloadSource.automatic)
                    Text("Hugging Face").tag(DownloadSource.huggingFace)
                    Text("ModelScope").tag(DownloadSource.modelScope)
                }
            } header: { Text("模型文件") }
        }
        // Load now, so the first sentence after a change is not the slow one.
        .onChange(of: prefs.engine) { app.dictation.preload() }
        .onChange(of: prefs.appleLocale) { app.dictation.preload() }
        .onChange(of: prefs.polish) { app.dictation.preload() }
    }
}

extension ModelSpec {
    var sizeText: String { totalSize.formatted(.byteCount(style: .file)) }
}

struct DownloadControl: View {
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
                Button("下载 \(spec.sizeText)") { app.download(spec) }
                if let error = app.downloadErrors[spec.id] {
                    Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.trailing)
                }
            }
        }
    }
}
