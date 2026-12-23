import AppKit
import GlyphCore
import SwiftUI

struct HistoryPage: View {
    @Bindable var prefs: Preferences
    @State private var isClearing = false

    var body: some View {
        Sheet(title: Page.history.title) {
            if !prefs.history.isEmpty {
                Button("清空") { isClearing = true }
                    .confirmationDialog("清空历史？", isPresented: $isClearing) {
                        Button("全部清空", role: .destructive) { prefs.history = [] }
                    } message: { Text("清空以后找不回来。") }
            }
        } content: {
            if prefs.history.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(prefs.keepHistory ? "还没有记录" : "历史已关闭").font(.system(size: 15))
                    Text(prefs.keepHistory ? "说过的话会留在这里，只存在这台 Mac 上。" : "在“通用”里可以打开。")
                        .font(.system(size: 12.5)).opacity(0.55)
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(prefs.history) { item in
                        HistoryEntry(prefs: prefs, item: item)
                        Hairline()
                    }
                }
            }
        }
    }
}

/// Something that was said. Correcting it here is how Glyph learns the words it gets wrong.
private struct HistoryEntry: View {
    let prefs: Preferences
    let item: HistoryItem
    // Not one optional: SwiftUI reads a field's binding once more after the field is gone.
    @State private var isCorrecting = false
    @State private var draft = ""
    @State private var isOpening = false
    /// The corrections there were when this one was first edited.
    @State private var known: [Correction]?
    @State private var lessons: [Correction] = []
    @State private var declined: Set<Correction> = []
    @State private var hasLearned = false
    @FocusState private var isEditing: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.date, format: .dateTime.month().day().hour().minute()).font(.system(size: 11)).opacity(0.45)
                if isCorrecting {
                    TextField("改正", text: $draft, axis: .vertical)
                        .labelsHidden().accessibilityLabel("改正").textFieldStyle(.plain).focused($isEditing)
                        // AppKit selects everything, and the first word said or typed would replace it all.
                        // Not through `selection:`, which loses against that every now and then.
                        .onChange(of: isEditing) {
                            guard isEditing, isOpening else { return }
                            isOpening = false
                            DispatchQueue.main.async { TextInserter.ownEditor?.moveToEndOfDocument(nil) }
                        }
                        .font(.system(size: 14.5, weight: .light)).lineSpacing(4)
                        .onSubmit(finish).onExitCommand { isCorrecting = false }
                    Hairline()
                } else {
                    Text(item.text).font(.system(size: 14.5, weight: .light)).lineSpacing(4).textSelection(.enabled)
                }
                if let raw = item.raw.map(asSpoken), raw != item.text {
                    Text("原话：\(raw)").font(.system(size: 12)).opacity(0.5).lineSpacing(3).textSelection(.enabled)
                }
                ForEach(lessons, id: \.self) { lesson in
                    HStack(spacing: 10) {
                        Mark(closed: false, size: 13)
                        if lesson.heard == lesson.meant {
                            Text("以后不再改“\(lesson.heard)”？").font(.system(size: 12.5))
                            Button("不再改") { prefs.learn(lesson); answer(lesson) }
                            Button("照旧") { declined.insert(lesson); answer(lesson) }
                        } else {
                            Text("以后都把“\(lesson.heard)”改成“\(lesson.meant)”？").font(.system(size: 12.5))
                            Button("记住") { prefs.learn(lesson); hasLearned = true; answer(lesson) }
                            Button("不用") { declined.insert(lesson); answer(lesson) }
                        }
                    }
                    .padding(.top, 4)
                }
                if hasLearned, lessons.isEmpty {
                    HStack(spacing: 10) {
                        Mark(size: 13)
                        Text("记住了。可以在“常用词”里删除。").font(.system(size: 12.5)).opacity(0.7)
                    }
                    .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
            if !isCorrecting {
                Button("改正") { (draft, isOpening, isCorrecting, isEditing) = (item.text, true, true, true) }
                Button("复制") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.text, forType: .string)
                }
                .padding(.leading, -8)
            } else {
                Button("改好了", action: finish)
            }
        }
        .padding(.vertical, 15)
        .contextMenu { Button("删除") { prefs.history.removeAll { $0.id == item.id } } }
    }

    private func finish() {
        guard isCorrecting else { return }
        isCorrecting = false
        let new = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != item.text, let i = prefs.history.firstIndex(where: { $0.id == item.id }) else { return }
        // Compared with what was heard, so that correcting one word after the other, or fixing
        // a typo in a correction, leads to the same questions as doing it all at once.
        let original = item.original ?? item.text
        if known == nil { known = prefs.corrections }
        lessons = Corrections.learnable(
            from: original, to: new, raw: item.raw ?? original, known: known ?? [], vocabulary: prefs.vocabulary
        ).filter { !declined.contains($0) && Set(Corrections.adding($0, to: prefs.corrections)) != Set(prefs.corrections) }
        hasLearned = false
        prefs.history[i].text = new
        prefs.history[i].original = original
    }

    /// Words that were misheard were not spoken, so those corrected in the text are corrected here too.
    private func asSpoken(_ raw: String) -> String {
        Corrections.apply(prefs.corrections.filter { item.text.contains($0.meant) }, to: raw, spacing: prefs.spacing)
    }

    private func answer(_ lesson: Correction) { lessons.removeAll { $0 == lesson } }
}
