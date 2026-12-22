import AppKit
import SwiftUI

struct HistoryPage: View {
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
