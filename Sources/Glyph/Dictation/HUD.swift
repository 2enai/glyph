import AppKit
import GlyphCore
import SwiftUI

/// The strip at the bottom of the screen while dictating. It never takes focus, so the
/// text field the user is in keeps its cursor.
@MainActor
final class HUDPanel {
    private let panel: NSPanel
    static let size = CGSize(width: 520, height: 110)
    var content: NSView { panel.contentView! }

    init(controller: DictationController, prefs: Preferences) {
        panel = NSPanel(
            contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: HUDView(controller: controller, prefs: prefs))
    }

    func update(for phase: DictationController.Phase) {
        // The text is in place: get out of the way at once, without a fade.
        guard phase != .idle else { panel.orderOut(nil); return }
        if phase == .recording || !panel.isVisible { place() }
        panel.orderFrontRegardless()
    }

    private func place() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        panel.setFrame(CGRect(
            x: area.midX - Self.size.width / 2, y: area.minY + 14, width: Self.size.width, height: Self.size.height),
            display: true)
    }
}

/// A small pill: the ring, and the words as they are recognized. Nothing in it is animated.
struct HUDView: View {
    let controller: DictationController
    let prefs: Preferences
    @Environment(\.colorScheme) private var scheme

    private var ink: Color { scheme == .dark ? .paper : .ink }
    private var paper: Color { scheme == .dark ? Color(white: 0.11) : .paper }

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if controller.phase != .idle { card }
        }
        .padding(.bottom, 18)
        .frame(width: HUDPanel.size.width, height: HUDPanel.size.height, alignment: .bottom)
        .environment(\.locale, prefs.interface.locale)
    }

    private var card: some View {
        HStack(spacing: 9) {
            InkRing.badge.path(in: CGRect(x: 0, y: 0, width: 24, height: 24)).fill(ink).frame(width: 24, height: 24)
            if let message { message.foregroundStyle(ink) }
        }
        .padding(.leading, 7).padding(.trailing, message == nil ? 7 : 15).padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(paper.opacity(0.97))
                .strokeBorder(ink.opacity(0.08), lineWidth: 0.5)
                .shadow(color: .black.opacity(0.22), radius: 10, y: 4))
    }

    private var message: AnyView? {
        switch controller.phase {
        case .idle: nil
        case .recording, .recognizing, .polishing:
            if prefs.livePreview, !controller.liveText.isEmpty {
                AnyView(transcript.opacity(controller.phase == .recording ? 1 : 0.6))
            } else if showsHint {
                AnyView(Text("说话吧，再按一下 \(TriggerKey.names(prefs.keys)) 完成").font(.system(size: 13)).opacity(0.55))
            } else {
                nil
            }
        case .copied:
            AnyView(VStack(alignment: .leading, spacing: 2) {
                transcript
                Text("已复制，按 ⌘V 粘贴").font(.system(size: 11)).opacity(0.55)
            })
        case .failed(let why), .notice(let why):
            AnyView(Text(why).font(.system(size: 13)).lineLimit(2))
        }
    }

    /// The newest words stay visible; older ones scroll off the front.
    private var transcript: some View {
        Hug(width: 420) {
            Text(Self.newest(of: controller.liveText))
                .font(.system(size: 14)).lineSpacing(2).lineLimit(2)
        }
    }

    /// Cuts the text to roughly two lines, counting a Latin letter as half a character.
    static func newest(of text: String) -> String {
        var width = 0.0
        var index = text.endIndex
        while index > text.startIndex {
            let previous = text.index(before: index)
            width += text[previous].isASCII ? 0.56 : 1
            if width > 55 { return "…" + text[index...] }
            index = previous
        }
        return text
    }

    /// Which keys to press, for the first few times.
    private var showsHint: Bool {
        controller.phase == .recording && !prefs.triggers.isEmpty && prefs.keepHistory && prefs.history.count < 3
    }
}

/// Wraps text at a width, then shrinks to the longest line.
private struct Hug: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(.init(width: width, height: nil))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: .init(width: width, height: nil))
    }
}
