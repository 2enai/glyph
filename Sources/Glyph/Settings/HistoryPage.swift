import AppKit
import SwiftUI

struct HistoryPage: View {
    @Bindable var prefs: Preferences

    var body: some View {
        Sheet(title: Page.history.title) {
            if !prefs.history.isEmpty { Button("清空") { prefs.history = [] } }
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
                        entry(item)
                        Hairline()
                    }
                }
            }
        }
    }

    private func entry(_ item: HistoryItem) -> some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.date, format: .dateTime.month().day().hour().minute()).font(.system(size: 11)).opacity(0.45)
                Text(item.text).font(.system(size: 14.5, weight: .light)).lineSpacing(4).textSelection(.enabled)
                if let raw = item.raw {
                    Text("原话：\(raw)").font(.system(size: 12)).opacity(0.5).lineSpacing(3).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            Button("复制") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.text, forType: .string)
            }
        }
        .padding(.vertical, 15)
        .contextMenu { Button("删除") { prefs.history.removeAll { $0.id == item.id } } }
    }
}
