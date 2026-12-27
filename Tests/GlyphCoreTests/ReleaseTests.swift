import Foundation
import Testing
@testable import GlyphCore

struct ReleaseTests {
    private func answer(_ tag: String, _ name: String) -> Data {
        Data(#"{"tag_name": "\#(tag)", "body": "", "assets": [{"name": "notes.txt", "size": 3, "browser_download_url": "https://example.com/n"}, {"name": "\#(name)", "size": 42, "browser_download_url": "https://example.com/g.zip"}]}"#.utf8)
    }

    @Test func readsWhatGitHubAnswers() {
        let release = Release(answer("v1.10", "Glyph-1.10.zip"))
        #expect(release?.version == "1.10")
        #expect(release?.size == 42)
        #expect(release?.zip.absoluteString == "https://example.com/g.zip")
    }

    @Test(arguments: [("v1.5", "Other-1.5.zip"), ("v1.5", "Glyph-1.4.zip"), ("1.5", "Glyph-1.5.zip"), ("v1.5-beta", "Glyph-1.5-beta.zip"),
                      ("v../../x", "Glyph-../../x.zip"), ("v", "Glyph-.zip"), ("v1.", "Glyph-1..zip"), ("v1.+5", "Glyph-1.+5.zip")])
    func ignoresWhatIsNotAVersionOfGlyph(_ tag: String, _ name: String) {
        #expect(Release(answer(tag, name)) == nil)
    }

    @Test func ignoresOtherAnswers() {
        #expect(Release(Data()) == nil)
        #expect(Release(Data(#"{"message": "API rate limit exceeded"}"#.utf8)) == nil)
    }

    @Test(arguments: [("1.5", "1.4", true), ("1.10", "1.9", true), ("2.0", "1.99", true), ("1.4.1", "1.4", true),
                      ("1.4", "1.4", false), ("1.4.0", "1.4", false), ("1.4", "1.5", false), ("1.9", "1.10", false), ("1.5", "", false)])
    func comparesVersionsByNumber(_ a: String, _ b: String, _ expected: Bool) {
        #expect(Release.isNewer(a, than: b) == expected)
    }

    @Test func downloadsAndContinues() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let zip = folder.appending(path: "Glyph-9.0.zip"), json = folder.appending(path: "latest.json")
        try Data(repeating: 7, count: 42).write(to: zip)
        try answer("v9.0", "Glyph-9.0.zip").replacing("https://example.com/g.zip", with: zip.absoluteString).write(to: json)
        let release = try #require(try await Release.fetch(from: json))
        let target = folder.appending(path: "a/b.zip")
        try await release.download(to: target) { _ in }
        #expect(try Data(contentsOf: target).count == 42)
    }
}

private extension Data {
    func replacing(_ a: String, with b: String) -> Data { Data(String(decoding: self, as: UTF8.self).replacingOccurrences(of: a, with: b).utf8) }
}
