import Foundation

/// "On Friday, no wait, on Monday": where somebody takes back what they just said.
///
/// This only decides when to ask the model about it, and what `PolishGuard` lets it leave out.
/// What the speaker meant instead is for the model to say.
struct SpokenCorrection {
    /// The words that announce it, with hesitations around them.
    var marker: Range<Int>
    /// The right version, up to the next punctuation, without 是, 应该是 and the like.
    var right: Range<Int>
    /// Leaves out who does it: 我发给法务了，不对，我发给财务了 may become 我已经发给财务了.
    var content: Range<Int>
    /// The first word that may be taken back.
    var from: Int
    /// Nothing in the right version says what it replaces: 去了北京，说错了，是上海.
    var isLoose: Bool
    /// The number that another one takes the place of.
    var number: Int?

    static let fillers = phrases(
        "怎么说呢", "就是说", "你知道", "you know", "i mean", "sort of", "kind of", "那个", "这个", "就是", "然后",
        "所以", "其实", "的话", "um", "umm", "uh", "uhm", "er", "erm", "hmm", "like", "so", "well", "okay", "ok",
        "呃", "嗯", "啊", "哦", "噢", "额", "唉", "诶", "哎", "呀", "嘛", "呢", "吧", "对")
    private static let markers = phrases(
        "不对", "不是", "不不", "啊不", "哦不", "噢不", "呃不", "啊不对", "哦不对", "噢不对", "呃不对", "啊不是", "哦不是", "说错了", "说错", "错了", "我说错了", "我是说", "我的意思是",
        "更正一下", "更正", "重新说", "说反了", "我说反了", "记错了", "我记错了", "搞错了", "我搞错了", "弄错了", "no wait", "wait no", "no no", "no sorry", "sorry", "i mean", "i meant", "actually", "actually no", "no actually", "口误", "scratch that", "or rather", "wait", "make that")
    /// Ordinary words unless a pause follows: 不是我不想去.
    private static let needPause = phrases("不对", "不是", "错了", "wait", "no no")
    /// Say outright that something is replaced.
    private static let replacing = phrases(
        "应该说", "应该是", "应该", "我说的是", "我的意思是", "还是改成", "改成", "改到", "换成", "i meant", "i mean", "lets do", "lets make it", "make it", "should be", "it should be")
    private static let openings = replacing + phrases("还是", "是", "its", "it is", "thats")
    private static let interjections: Set<String> = ["啊", "哦", "噢", "呃", "嗯", "哎", "唉", "oh", "um", "uh"]
    private static let pronouns: Set<String> = ["我", "你", "您", "他", "她", "它", "们", "咱", "i", "you", "he", "she", "it", "we", "they", "im", "ive", "ill", "id", "youre", "hes", "shes", "were", "theyre", "theres"]
    /// In every other sentence, so they say nothing about what is replaced.
    private static let common: Set<String> = ["是", "的", "了", "有", "也", "就", "都", "不", "没", "a", "the", "is", "are", "and", "but"]
    private static let negations: Set<String> = ["不", "没", "别", "not", "dont", "cant", "never"]
    static let denials: Set<String> = [
        "不", "没", "别", "无", "非", "未", "勿", "not", "no", "never", "none", "without", "dont", "cant", "wont", "didnt", "doesnt", "isnt", "arent",
        "wasnt", "werent", "havent", "hasnt", "hadnt", "couldnt", "shouldnt", "wouldnt"]
    private static let times = phrases(
        "周", "星期", "礼拜", "下周", "下个", "上周", "本周", "今天", "明天", "后天", "昨天", "前天", "今晚", "明晚", "早上", "上午", "中午", "下午", "晚上", "月底", "年底",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "today", "tomorrow", "tonight", "next", "noon", "morning", "afternoon", "evening")

    static func phrases(_ all: String...) -> [[String]] { all.map { SpokenToken.scan($0).map(\.text) }.sorted { $0.count > $1.count } }
    static func prefix(_ phrases: [[String]], _ words: ArraySlice<String>) -> Int? { phrases.first { words.starts(with: $0) }?.count }
    static func isWordless(_ words: ArraySlice<String>) -> Bool {
        var rest = words
        while let n = prefix(fillers, rest) { rest = rest.dropFirst(n) }
        return rest.isEmpty
    }

    /// All corrections in a sentence, in order.
    static func find(in tokens: [SpokenToken]) -> [SpokenCorrection] {
        let words = tokens.map(\.text)
        var out: [SpokenCorrection] = []
        var i = 0
        while i < words.count {
            guard let marker = markerRange(tokens, words, at: i) else { i += 1; continue }
            i = marker.upperBound
            if let found = correction(tokens, words, marker: marker) { out.append(found) }
        }
        return out
    }

    private static func markerRange(_ tokens: [SpokenToken], _ words: [String], at start: Int) -> Range<Int>? {
        guard start > 0, tokens[start - 1].ends || interjections.contains(words[start - 1]) || interjections.contains(words[start]) else { return nil }
        var i = start, found = false, pauses = false
        while i < words.count {
            if let n = prefix(markers, words[i...]) {
                pauses = tokens[i + n - 1].ends
                let isOrdinary = needPause.contains(Array(words[i..<(i + n)])) && !pauses && !interjections.contains(words[i - 1])
                    && prefix(markers, words[(i + n)...]) == nil
                if isOrdinary { break }
                found = true
                i += n
            } else if found, words[i] == "不" {
                i += 1  // 不不不
            } else if interjections.contains(words[i]) {
                i += 1
            } else { break }
        }
        return found ? start..<i : nil
    }

    private static func correction(_ tokens: [SpokenToken], _ words: [String], marker: Range<Int>) -> SpokenCorrection? {
        var start = marker.upperBound, isExplicit = false
        while start < words.count {
            if let n = prefix(fillers, words[start...]) ?? prefix(openings, words[start...]) {
                if prefix(replacing, words[start...]) == n { isExplicit = true }
                start += n
            } else { break }
        }
        guard start < words.count else { return nil }
        var end = start
        while end < words.count {
            // The next correction already: 周五，不对，周六，不对，周日.
            if end > start, tokens[end - 1].ends { break }
            end += 1
        }
        let right = Array(words[start..<end])
        // 他说周五开会。不对，他记错了。 小明来了，不对，小红也来了。
        guard !right.contains(where: ["错", "也", "too", "also"].contains) else { return nil }

        let earliest = max(0, marker.lowerBound - 40)
        let left = words[earliest..<marker.lowerBound]
        func first(_ word: String) -> Int? { left.firstIndex(of: word) }
        let subject = right.prefix { pronouns.contains($0) }
        let content = Array(right.dropFirst(subject.count))
        guard let head = content.first else { return nil }

        var match: Int?
        var number: Int?
        if head.hasPrefix("#") {
            // 十月五号出发，三个人，不对，六号: the one that counts the same thing, or else the last one.
            func unit(_ i: Int) -> String? { i + 1 < words.count && !tokens[i].ends ? words[i + 1] : nil }
            let numbers = left.indices.filter { left[$0].hasPrefix("#") }, wanted = unit(start + subject.count)
            number = numbers.last { unit($0) == wanted } ?? numbers.last
            match = number
        } else if !common.contains(head) { match = first(head) }
        // staging 的 database，sorry，production 的 database: the same thing, only another one.
        if match == nil, let i = content.prefix(4).dropFirst().firstIndex(where: { !common.contains($0) && !pronouns.contains($0) && left.contains($0) }) {
            match = left.lastIndex(of: content[i]).map { max(earliest, $0 - i) }
        }
        if match == nil, prefix(times, content[...]) != nil {
            match = left.indices.last { prefix(times, left[$0...]) != nil }.map { last in
                // 下周五 starts at 下.
                left.indices.first { $0 <= last && prefix(times, left[$0...]) != nil && last - $0 < 4 } ?? last
            }
        }
        if let match {
            // 我们周五去，不对，我们周一去: the whole clause is said again.
            let from = subject.first.flatMap(first).map { min($0, match) } ?? match
            return .init(marker: marker, right: start..<end, content: (start + subject.count)..<end, from: from, isLoose: false, number: number)
        }
        let short = right.count <= 4 && subject.isEmpty && !right.contains(where: negations.contains)
        guard isExplicit || short else { return nil }
        return .init(marker: marker, right: start..<end, content: start..<end, from: max(earliest, marker.lowerBound - right.count - 4), isLoose: true)
    }
}
