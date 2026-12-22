import Foundation
import GlyphCore
import Observation

/// A string in the language of the interface. SwiftUI does this by itself for literals in `Text`
/// and friends; everything that is passed around as a `String` has to go through here.
/// The Chinese text is the key, translations are in `Resources/en.lproj`.
func L(_ text: String.LocalizationValue) -> String { String(localized: text) }

enum TriggerKey: String, Codable, CaseIterable {
    case control, option, rightCommand, rightOption, off

    var title: String {
        switch self {
        case .control: "Control ⌃"
        case .option: "Option ⌥"
        case .rightCommand: L("右 Command ⌘")
        case .rightOption: L("右 Option ⌥")
        case .off: L("不用键盘触发")
        }
    }
    /// How the key is named in running text.
    var name: String {
        switch self {
        case .control: "Control"
        case .option: "Option"
        case .rightCommand: L("右 Command")
        case .rightOption: L("右 Option")
        case .off: ""
        }
    }
    /// Virtual key codes that count as this key.
    var keyCodes: Set<Int64> {
        switch self {
        case .control: [59, 62]
        case .option: [58, 61]
        case .rightCommand: [54]
        case .rightOption: [61]
        case .off: []
        }
    }
}

/// One button on one external device.
struct DeviceBinding: Codable, Equatable {
    var vendorID: Int
    var productID: Int
    var deviceName: String
    var usagePage: Int
    var usage: Int

    var buttonName: String {
        switch usagePage {
        case 0x09: L("按钮 \(usage)")
        case 0x0C: L("媒体键 \(usage)")
        case 0x07: L("按键 \(usage)")
        default: L("控件 \(usagePage)-\(usage)")
        }
    }
}

struct HistoryItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var text: String
    var raw: String?
}

@MainActor @Observable
final class Preferences {
    @ObservationIgnored private let defaults: UserDefaults

    var trigger: TriggerKey { didSet { save(trigger, "trigger") } }
    var engine: EngineChoice { didSet { save(engine, "engine") } }
    var appleLocale: String { didSet { save(appleLocale, "appleLocale") } }
    var polish: Bool { didSet { save(polish, "polish") } }
    var livePreview: Bool { didSet { save(livePreview, "livePreview") } }
    var spacing: Bool { didSet { save(spacing, "spacing") } }
    var sounds: Bool { didSet { save(sounds, "sounds") } }
    var keepHistory: Bool { didSet { save(keepHistory, "keepHistory"); if !keepHistory { history = [] } } }
    var microphoneUID: String? { didSet { save(microphoneUID, "microphoneUID") } }
    var vocabulary: [String] { didSet { save(vocabulary, "vocabulary") } }
    var device: DeviceBinding? { didSet { save(device, "device") } }
    var downloadSource: DownloadSource { didSet { save(downloadSource, "downloadSource") } }
    var history: [HistoryItem] { didSet { save(history, "history") } }

    static let starterVocabulary = [
        "Qwen", "Claude", "Claude Code", "GitHub", "Linear", "Slack", "Cursor", "Vercel",
        "Supabase", "React", "TypeScript", "Python", "Swift", "PR", "API",
    ]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func load<T: Decodable>(_ key: String, _ fallback: T) -> T {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fallback
        }
        trigger = load("trigger", .control)
        engine = load("engine", .qwenLarge)
        appleLocale = load("appleLocale", "zh-CN")
        polish = load("polish", true)
        livePreview = load("livePreview", true)
        spacing = load("spacing", true)
        sounds = load("sounds", true)
        keepHistory = load("keepHistory", true)
        microphoneUID = load("microphoneUID", nil)
        vocabulary = load("vocabulary", Self.starterVocabulary)
        device = load("device", nil)
        downloadSource = load("downloadSource", .automatic)
        history = load("history", [])
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    func remember(_ text: String, raw: String) {
        guard keepHistory else { return }
        history.insert(HistoryItem(text: text, raw: raw == text ? nil : raw), at: 0)
        if history.count > 100 { history.removeLast(history.count - 100) }
    }
}
