import GlyphCore
import Testing

@Suite struct LanguageTests {
    @Test(arguments: [
        (["en-US", "zh-Hans-US"], Language.english),
        (["zh-Hans-CN", "en-CN"], .chinese),
        (["ja-JP", "zh-Hans-JP"], .chinese),
        (["ja-JP"], .english),
        ([], .english),
    ])
    func picksTheFirstLanguageItHas(_ wanted: [String], _ expected: Language) {
        #expect(Language.preferred(among: wanted) == expected)
    }
}
