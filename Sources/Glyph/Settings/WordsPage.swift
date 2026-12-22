import SwiftUI

struct WordsPage: View {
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
