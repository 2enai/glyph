import Foundation

/// The languages Glyph's own text comes in.
public enum Language: String, CaseIterable, Sendable {
    // English first: it is what someone gets who reads neither.
    case english = "en", chinese = "zh-Hans"

    /// What the interface speaks right now. Changes while the app runs.
    nonisolated(unsafe) public static var current = preferred()

    /// The best match for a list of languages as System Settings keeps it, by default the system's own.
    public static func preferred(among languages: [String]? = nil) -> Language {
        func list(_ domain: [String: Any]?) -> [String]? { domain?["AppleLanguages"] as? [String] }
        let defaults = UserDefaults.standard
        let wanted = languages
            ?? list(defaults.volatileDomain(forName: UserDefaults.argumentDomain))
            ?? list(defaults.persistentDomain(forName: UserDefaults.globalDomain)) ?? []
        return Bundle.preferredLocalizations(from: allCases.map(\.rawValue), forPreferences: wanted)
            .first.flatMap(Language.init) ?? .english
    }

    /// Whether Chinese is anywhere among the languages of the system.
    public static var isChineseRead: Bool {
        let all = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
        return all?.contains { $0.hasPrefix("zh") } ?? false
    }

    /// Its name in the language itself, so that everybody finds their own.
    public var name: String { self == .chinese ? "简体中文" : "English" }
    public var locale: Locale { Locale(identifier: rawValue) }

    fileprivate var bundle: Bundle { Self.bundles[self] ?? .main }
    private static let bundles = Dictionary(uniqueKeysWithValues: allCases.compactMap { language in
        Bundle.main.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:)).map { (language, $0) }
    })
}

/// A string in the language of the interface. SwiftUI does this by itself for literals in `Text`
/// and friends; everything that is passed around as a `String` has to go through here.
/// The Chinese text is the key, translations are in `Resources/en.lproj`.
public func L(_ text: String.LocalizationValue) -> String {
    let language = Language.current
    return String(localized: text, bundle: language.bundle, locale: language.locale)
}
