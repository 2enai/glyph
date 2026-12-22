import Foundation
import Testing

/// The Chinese text in the source is the key for every translation.
@Suite struct LocalizationTests {
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// `%@`, `%lld` and `\(…)` all become `%`, so that keys can be compared.
    private static func plain(_ text: String) -> String {
        var out = "", depth = 0, previous: Character = " "
        for c in text.replacing("%@", with: "%").replacing("%lld", with: "%") {
            if depth > 0 { depth += c == "(" ? 1 : c == ")" ? -1 : 0 }
            else if c == "(", previous == "\\" { out.removeLast(); out += "%"; depth = 1 }
            else { out.append(c) }
            previous = c
        }
        return out
    }

    @Test func everyChineseStringHasAnEnglishTranslation() throws {
        let data = try Data(contentsOf: Self.root.appending(path: "Resources/en.lproj/Localizable.strings"))
        let table = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
        let translated = Set(table.keys.map(Self.plain))

        var files = ["GlyphCore/ModelStore.swift", "GlyphCore/AppleTranscriber.swift"].map { Self.root.appending(path: "Sources/\($0)") }
        for folder in ["App", "Dictation", "Triggers", "Settings"] {
            let place = Self.root.appending(path: "Sources/Glyph/\(folder)")
            files += try FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)
        }
        var missing: [String] = [], seen = 0
        for file in files where file.pathExtension == "swift" {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                for match in line.matches(of: #/"((?:[^"\\]|\\.)*)"/#) {
                    let text = String(match.1)
                    guard text.contains(where: { ("\u{4E00}"..."\u{9FFF}").contains($0) }) else { continue }
                    seen += 1
                    if !translated.contains(Self.plain(text)) { missing.append("\(file.lastPathComponent): \(text)") }
                }
            }
        }
        #expect(seen > 80)
        #expect(missing.isEmpty, "add these to Resources/en.lproj/Localizable.strings: \(missing)")
    }
}
