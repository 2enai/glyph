import SwiftUI

struct WordsPage: View {
    @Bindable var prefs: Preferences
    @State private var text = ""

    var body: some View {
        Sheet(title: Page.words.title) {
            Block(title: "一行一个", note: "人名、产品名、公司名、技术词。AI 听的时候会优先往这些词上靠，比如把“鲲”听对成 Qwen。放最常说错的几十个就够，太多反而会干扰。") {
                TextEditor(text: $text)
                    .font(.system(size: 15, weight: .light)).lineSpacing(5)
                    .scrollContentBackground(.hidden)
                    .frame(height: 340).padding(.horizontal, -5)
                    .accessibilityLabel("常用词")
            }
        }
        .onAppear { text = prefs.vocabulary.joined(separator: "\n") }
        .onChange(of: text) {
            prefs.vocabulary = text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }
}
