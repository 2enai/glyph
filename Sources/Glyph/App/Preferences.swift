import CoreGraphics
import Foundation
import GlyphCore
import Observation

enum TriggerKey: String, Codable, CaseIterable {
    case control, fn, option, rightCommand, rightOption

    var title: String {
        switch self {
        case .control: "Control ⌃"
        case .fn: L("Fn（地球键）")
        case .option: "Option ⌥"
        case .rightCommand: L("右 Command ⌘")
        case .rightOption: L("右 Option ⌥")
        }
    }
    /// How the key is named in running text.
    var name: String {
        switch self {
        case .control: "Control"
        case .fn: "Fn"
        case .option: "Option"
        case .rightCommand: L("右 Command")
        case .rightOption: L("右 Option")
        }
    }
    /// Virtual key codes that count as this key.
    var keyCodes: Set<Int64> {
        switch self {
        case .control: [59, 62]
        case .fn: [63]
        case .option: [58, 61]
        case .rightCommand: [54]
        case .rightOption: [61]
        }
    }
    var flag: CGEventFlags {
        switch self {
        case .control: .maskControl
        case .fn: .maskSecondaryFn
        case .option, .rightOption: .maskAlternate
        case .rightCommand: .maskCommand
        }
    }
    /// The others are pressed all the time on the way to a shortcut.
    var canTapOnce: Bool { [.fn, .rightCommand, .rightOption].contains(self) }

    /// "Control or Fn"
    static func names(_ keys: [TriggerKey]) -> String { keys.map(\.name).joined(separator: L(" 或 ")) }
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
    /// The text before the user corrected it.
    var original: String?
}

@MainActor @Observable
final class Preferences {
    @ObservationIgnored private let defaults: UserDefaults

    /// The language of the interface, nil to follow the system. Kept where System Settings keeps
    /// the language it lets people choose for a single app, so that the two always agree.
    var language: Language? {
        didSet {
            if let language {
                defaults.set([language.rawValue], forKey: "AppleLanguages")
            } else {
                defaults.removeObject(forKey: "AppleLanguages")
            }
            Language.current = interface
            onLanguageChange()
        }
    }
    var interface: Language { language ?? .preferred() }
    @ObservationIgnored var onLanguageChange = {}

    /// Each of them works. Without any, only a device or a link starts.
    var triggers: Set<TriggerKey> { didSet { save(triggers, "triggers") } }
    /// The keys for which one tap is enough to start, whether they are in use or not.
    var oneTapKeys: Set<TriggerKey> { didSet { save(oneTapKeys, "oneTapKeys") } }
    /// The keys in use, always in the same order.
    var keys: [TriggerKey] { TriggerKey.allCases.filter(triggers.contains) }
    func startsWithOneTap(_ key: TriggerKey) -> Bool { key.canTapOnce && oneTapKeys.contains(key) }
    var engine: EngineChoice { didSet { save(engine, "engine") } }
    var appleLocale: String { didSet { save(appleLocale, "appleLocale") } }
    var polish: Bool { didSet { save(polish, "polish") } }
    var livePreview: Bool { didSet { save(livePreview, "livePreview") } }
    var spacing: Bool { didSet { save(spacing, "spacing") } }
    /// Whether the text ends with its full stop.
    var finalStop: Bool { didSet { save(finalStop, "finalStop") } }
    var sounds: Bool { didSet { save(sounds, "sounds") } }
    var keepHistory: Bool { didSet { save(keepHistory, "keepHistory"); if !keepHistory { history = [] } } }
    var microphoneUID: String? { didSet { save(microphoneUID, "microphoneUID") } }
    var vocabulary: [String] { didSet { save(vocabulary, "vocabulary") } }
    var corrections: [Correction] { didSet { save(corrections, "corrections") } }
    /// Whether glyph:// links work. Any app can open them, and web pages can too.
    var allowsLinks: Bool { didSet { save(allowsLinks, "allowsLinks") } }
    var device: DeviceBinding? { didSet { save(device, "device") } }
    var bean: BeanRecord? { didSet { save(bean, "bean") } }
    var checksForUpdates: Bool { didSet { save(checksForUpdates, "checksForUpdates") } }
    /// Glyph has just replaced itself with this version.
    var updatedTo: String? { didSet { save(updatedTo, "updatedTo") } }
    /// Models that were on their way then.
    var interruptedDownloads: [String] { didSet { save(interruptedDownloads, "interruptedDownloads") } }
    var downloadSource: DownloadSource { didSet { save(downloadSource, "downloadSource") } }
    var history: [HistoryItem] { didSet { save(history, "history") } }

    static let starterVocabulary = [
        "Qwen", "Claude", "Claude Code", "GitHub", "Linear", "Slack", "Cursor", "Vercel",
        "Supabase", "React", "TypeScript", "Python", "Swift", "PR", "API",
    ]

    /// The checks in `Dev` bring a domain of their own.
    init(domain: String? = nil) {
        let defaults = domain.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        self.defaults = defaults
        // Asked for by domain, because a plain lookup also finds the language of the system.
        let own = (domain ?? Bundle.main.bundleIdentifier).flatMap { defaults.persistentDomain(forName: $0) }
        language = (own?["AppleLanguages"] as? [String]).map { .preferred(among: $0) }
        func load<T: Decodable>(_ key: String, _ fallback: T) -> T {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fallback
        }
        // Up to 1.4 there was one key, or "off".
        let only = TriggerKey(rawValue: load("trigger", "control"))
        var oneTap: Set<TriggerKey> = [.fn]
        if let only, only.canTapOnce { if load("tapsOnce", false) { oneTap.insert(only) } else { oneTap.remove(only) } }
        triggers = load("triggers", only.map { [$0] } ?? [])
        oneTapKeys = load("oneTapKeys", oneTap)
        engine = load("engine", .qwenSmall)
        appleLocale = load("appleLocale", Language.isChineseRead ? "zh-CN" : "en-US")
        polish = load("polish", true)
        livePreview = load("livePreview", true)
        spacing = load("spacing", true)
        finalStop = load("finalStop", true)
        sounds = load("sounds", true)
        keepHistory = load("keepHistory", true)
        microphoneUID = load("microphoneUID", nil)
        vocabulary = load("vocabulary", Self.starterVocabulary)
        corrections = load("corrections", [])
        allowsLinks = load("allowsLinks", false)
        device = load("device", nil)
        bean = load("bean", nil)
        checksForUpdates = load("checksForUpdates", true)
        updatedTo = load("updatedTo", nil)
        interruptedDownloads = load("interruptedDownloads", [])
        downloadSource = load("downloadSource", .automatic)
        history = load("history", [])
        Language.current = interface
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    /// The large model was the default up to 1.3. Whoever has it and never chose keeps it.
    func keepLargeModel(_ isInstalled: (ModelSpec) -> Bool) {
        if defaults.data(forKey: "engine") == nil, isInstalled(.asrLarge) { engine = .qwenLarge }
    }

    func learn(_ correction: Correction) { corrections = Corrections.adding(correction, to: corrections) }

    /// One per line. Those that are there already stay where they are.
    func addWords(_ text: String) {
        for word in Self.words(in: text) where !vocabulary.contains(word) { vocabulary.append(word) }
    }
    static func words(in text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func remember(_ text: String, raw: String) {
        guard keepHistory else { return }
        history.insert(HistoryItem(text: text, raw: raw == text ? nil : raw), at: 0)
        if history.count > 100 { history.removeLast(history.count - 100) }
    }
}
