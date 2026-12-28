import SwiftUI

// The look of the settings window: ink on fogged glass, after the film Arrival. One dark tone on
// a grey haze, hairlines instead of boxes, a lot of empty space. Nothing moves.

extension Color {
    /// Ink on light fog, paper on dark fog.
    static let figure = Color(nsColor: NSColor(name: nil) {
        NSColor($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? Color.paper : .ink)
    })
}

/// The wall of haze behind every page, with the page's ring standing in it, far away.
struct Fog: View {
    /// None on the page that has a ring of its own in front.
    let ring: InkRing?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        GeometryReader { area in
            ZStack {
                LinearGradient(
                    colors: dark ? [Color(red: 0.10, green: 0.112, blue: 0.118), Color(red: 0.055, green: 0.062, blue: 0.067)]
                        : [Color(red: 0.90, green: 0.912, blue: 0.914), Color(red: 0.775, green: 0.80, blue: 0.808)],
                    startPoint: .top, endPoint: .bottom)
                RadialGradient(
                    colors: [dark ? Color(red: 0.235, green: 0.26, blue: 0.27).opacity(0.75) : .white.opacity(0.85), .clear],
                    center: UnitPoint(x: 0.66, y: 0.30), startRadius: 0, endRadius: area.size.width * 0.62)
                if let ring {
                    Inked(ring: ring, color: .figure, oversample: 1)
                        .frame(width: 760, height: 760)
                        .blur(radius: 12)
                        .opacity(dark ? 0.085 : 0.07)
                        .position(x: area.size.width - 90, y: area.size.height - 120)
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// A page: a quiet title, then its blocks.
struct Sheet<Trailing: View, Content: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.system(size: 30, weight: .light)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    trailing
                }
                content
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(EdgeInsets(top: 52, leading: 36, bottom: 48, trailing: 48))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }
}
extension Sheet where Trailing == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, trailing: { EmptyView() }, content: content)
    }
}

/// Rows under a small heading, separated by hairlines.
struct Block<Content: View>: View {
    var title: LocalizedStringKey?
    var note: LocalizedStringKey?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title).font(.system(size: 11, weight: .medium)).kerning(1.2).opacity(0.5)
                    .padding(.bottom, 9).accessibilityAddTraits(.isHeader)
            }
            Hairline()
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    row.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
                    Hairline()
                }
            }
            if let note {
                Text(note).font(.system(size: 12)).opacity(0.55).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 11)
            }
        }
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Color.figure.opacity(0.13)).frame(height: 0.5) }
}

/// Text on the left, a control on the right.
struct Line<Control: View>: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    @ViewBuilder var control: Control

    init(_ title: LocalizedStringKey, _ detail: LocalizedStringKey? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13.5))
                if let detail {
                    Text(detail).font(.system(size: 12)).opacity(0.55).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            control
        }
    }
}

struct Switch: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    @Binding var isOn: Bool
    @Environment(\.colorScheme) private var scheme

    init(_ title: LocalizedStringKey, _ detail: LocalizedStringKey? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        Line(title, detail) {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .tint(scheme == .dark ? Color(white: 0.56) : Color(white: 0.16))
        }
    }
}

/// Picks one of a few things. Looks like the other buttons; the system's own menu opens below it.
struct Choice<Value: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let options: [(value: Value, name: String)]

    init(_ title: LocalizedStringKey, selection: Binding<Value>, options: [(value: Value, name: String)]) {
        self.title = title
        _selection = selection
        self.options = options
    }

    private var current: String { options.first { $0.value == selection }?.name ?? "–" }

    var body: some View {
        Dropdown(title: title, current: current) {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.value) { Text(verbatim: $0.name).tag($0.value) }
            }
            .pickerStyle(.inline).labelsHidden()
        }
    }
}

/// The same for any number of them, also none.
struct Choices<Value: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Set<Value>
    let options: [(value: Value, name: String)]
    let summary: String

    init(_ title: LocalizedStringKey, selection: Binding<Set<Value>>, options: [(value: Value, name: String)], summary: String) {
        self.title = title
        _selection = selection
        self.options = options
        self.summary = summary
    }

    var body: some View {
        Dropdown(title: title, current: summary) {
            ForEach(options, id: \.value) { Toggle($0.name, isOn: $selection[contains: $0.value]) }
        }
    }
}

extension Set {
    /// For a control that switches one of them.
    subscript(contains member: Element) -> Bool {
        get { contains(member) }
        set { if newValue { insert(member) } else { remove(member) } }
    }
}

private struct Dropdown<Items: View>: View {
    let title: LocalizedStringKey
    let current: String
    @ViewBuilder let items: Items

    var body: some View {
        Line(title) {
            Menu { items } label: {
                HStack(spacing: 7) {
                    Text(verbatim: current)
                    Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .semibold)).opacity(0.55)
                }
            }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(Text(title)).accessibilityValue(Text(verbatim: current))
        }
    }
}

/// The logo at the size of a letter. Closed means chosen or done, open means not yet.
struct Mark: View {
    var closed = true
    var size: CGFloat = 15
    var body: some View {
        InkRing.small(open: !closed).path(in: CGRect(x: 0, y: 0, width: size, height: size))
            .fill(Color.figure.opacity(closed ? 1 : 0.38)).frame(width: size, height: size)
    }
}

/// A thin outline that fills with a breath of ink under the pointer.
struct InkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 12.5)).lineLimit(1)
                .padding(.horizontal, 13).padding(.vertical, 5)
                .background(Capsule().fill(Color.figure.opacity(configuration.isPressed ? 0.16 : hovering ? 0.08 : 0)))
                .overlay(Capsule().inset(by: 0.5).stroke(Color.figure.opacity(0.32), lineWidth: 0.75))
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { hovering = $0 }
        }
    }
}
