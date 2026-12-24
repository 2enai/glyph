import GlyphCore
import SwiftUI

struct WordsPage: View {
    @Bindable var prefs: Preferences
    @State private var text = ""
    @State private var heard = ""
    @State private var meant = ""

    var body: some View {
        Sheet(title: Page.words.title) {
            Block(title: "一行一个", note: "人名、产品名、公司名、技术词。AI 听的时候会优先往这些词上靠，比如把“鲲”听对成 Qwen。放最常说错的几十个就够，太多反而会干扰。") {
                TextEditor(text: $text)
                    .font(.system(size: 15, weight: .light)).lineSpacing(5)
                    .scrollContentBackground(.hidden)
                    .frame(height: 236).padding(.horizontal, -5)
                    .accessibilityLabel("常用词")
            }

            Block(title: "听错时改成", note: "听到左边的，就写成右边的。在“历史”里改正听错的词时，也会问你要不要记住。") {
                HStack(spacing: 10) {
                    WordField(title: "听到的", text: $heard)
                    Text(verbatim: "→").opacity(0.4)
                    WordField(title: "应该是", text: $meant)
                    Button("添加", action: add).disabled(new == nil)
                }
                .textFieldStyle(.plain).font(.system(size: 13.5)).onSubmit(add)
                ForEach(prefs.corrections, id: \.self) { correction in
                    HStack(spacing: 10) {
                        Text(verbatim: correction.heard).opacity(0.55)
                        Text(verbatim: "→").opacity(0.4)
                        Text(verbatim: correction.meant)
                        Spacer(minLength: 0)
                        Button("删除") { prefs.corrections.removeAll { $0 == correction } }
                    }
                    .font(.system(size: 13.5))
                }
            }
        }
        .onAppear { text = prefs.vocabulary.joined(separator: "\n") }
        .onChange(of: text) { prefs.vocabulary = Preferences.words(in: text) }
        // Added from the menu while this page is open.
        .onChange(of: prefs.vocabulary) {
            if prefs.vocabulary != Preferences.words(in: text) { text = prefs.vocabulary.joined(separator: "\n") }
        }
    }

    private var new: Correction? {
        let a = heard.trimmingCharacters(in: .whitespaces), b = meant.trimmingCharacters(in: .whitespaces)
        let correction = Correction(heard: a, meant: b)
        // Punctuation alone, for example, is never corrected.
        return b.isEmpty || Corrections.apply([correction], to: a) == a ? nil : correction
    }
    private func add() {
        guard let new else { return }
        prefs.learn(new)
        (heard, meant) = ("", "")
    }
}

private struct WordField: View {
    let title: LocalizedStringKey
    @Binding var text: String
    @FocusState private var isActive: Bool

    var body: some View {
        TextField(title, text: $text, prompt: Text(verbatim: "")).accessibilityLabel(title).focused($isActive)
            // Hidden while typing: pinyin that is not a word yet does not count as text.
            .background(alignment: .leading) { if text.isEmpty, !isActive { Text(title).opacity(0.32).accessibilityHidden(true) } }
    }
}
