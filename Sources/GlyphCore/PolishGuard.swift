import Foundation

/// Checks that a language model only tidied the dictated text.
///
/// Small models sometimes answer a dictated question, translate a word, or drop a clause.
/// The guard aligns both texts and demands a reason for every difference: each deletion must
/// be a hesitation, a repetition or a spoken correction, and every number must have been
/// said. Otherwise the caller keeps the original words.
public enum PolishGuard {
    /// Words people say while thinking, as token sequences. Longest first, so 就是说 wins over 就是.
    private static let fillers = [
        "怎么说呢", "就是说", "你知道", "you know", "i mean", "sort of", "kind of", "那个", "这个", "就是", "然后",
        "所以", "其实", "的话", "um", "umm", "uh", "uhm", "er", "erm", "hmm", "like", "so", "well", "okay", "ok",
        "呃", "嗯", "啊", "哦", "噢", "额", "唉", "诶", "哎", "呀", "嘛", "呢", "吧", "对",
    ].map(tokens).sorted { $0.count > $1.count }
    /// Words that announce "forget what I just said".
    private static let corrections = [
        "不对", "不是", "不不", "啊不", "哦不", "噢不", "呃不", "说错", "错了", "我是说", "更正", "重新说",
        "no wait", "sorry", "i mean", "actually", "scratch that",
    ].map(tokens)
    private static let negations: Set<String> = ["不", "没", "别", "无", "非", "未", "勿"]
    private static let numerals = Set("零〇一二两三四五六七八九十百千万亿点半")

    public static func accepts(raw: String, polished: String) -> Bool {
        // 百分之三十 -> 30% drops three characters that are part of the number.
        let raw = raw.replacingOccurrences(of: "百分之", with: "")
        let a = tokens(raw), b = tokens(polished)
        guard !a.isEmpty, !b.isEmpty else { return a.isEmpty && b.isEmpty }
        guard numbersWereSpoken(raw: raw, polished: polished) else { return false }
        // 不是我不想去 and 不是，我不想去 are opposites.
        guard count("不是，", in: polished) <= count("不是，", in: raw) else { return false }

        let kept = align(a, b)
        let invented = b.count - kept.filter { $0 }.count
        guard Double(invented) <= max(1, Double(b.count) * 0.1) else { return false }

        var start = 0
        while start < a.count {
            guard !kept[start] else { start += 1; continue }
            var end = start
            while end < a.count, !kept[end] { end += 1 }
            guard isExplained(a, start..<end) else { return false }
            start = end
        }
        return true
    }

    /// Whether removing `run` from `all` is something a tidy-up may do.
    private static func isExplained(_ all: [String], _ run: Range<Int>) -> Bool {
        let removed = Array(all[run])
        let rest = removing(fillers, from: removed)
        if rest.isEmpty { return true }

        // A stutter: the same words stand right before or right after.
        for words in [removed, rest] {
            let n = words.count
            if run.upperBound + n <= all.count, Array(all[run.upperBound..<(run.upperBound + n)]) == words { return true }
            if run.lowerBound >= n, Array(all[(run.lowerBound - n)..<run.lowerBound]) == words { return true }
        }

        // A correction must remove the wrong words along with the 不对. Removing only the
        // 不对 would leave both versions standing.
        let withoutMarker = removing(corrections, from: removed)
        if withoutMarker.count < removed.count {
            return !removing(fillers, from: withoutMarker).allSatisfy { ["不", "是"].contains($0) }
        }

        // One loose particle (的, 了, 把…), but never a negation, a number or a foreign word.
        return rest.count == 1 && rest[0] != "#" && !negations.contains(rest[0]) && rest[0].first?.isASCII == false
    }

    private static func removing(_ phrases: [[String]], from words: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < words.count {
            if let hit = phrases.first(where: { words[i...].starts(with: $0) }) { i += hit.count } else { out.append(words[i]); i += 1 }
        }
        return out
    }

    private static func count(_ needle: String, in text: String) -> Int { text.components(separatedBy: needle).count - 1 }

    // MARK: Numbers

    /// Every digit group in the output has to match something in the input.
    static func numbersWereSpoken(raw: String, polished: String) -> Bool {
        var spoken = Set(digitGroups(raw))
        for phrase in numeralPhrases(raw) {
            let parts = phrase.split(whereSeparator: { "点万亿".contains($0) }).map(String.init)
            for part in parts {
                let plain = part.replacingOccurrences(of: "半", with: "")
                if let n = TextNormalizer.number(plain, ""), !plain.isEmpty { spoken.insert(n) }
            }
            if phrase.contains("半") { spoken.formUnion(["30", "5"]) }
            // 四点零五 is 4:05.
            if let last = parts.last, last.first == "零", let n = TextNormalizer.number(last, "") { spoken.insert("0" + n) }
            // Digits read one by one after 点, and years like 二零二六.
            spoken.insert(phrase.compactMap { "零一二三四五六七八九".firstIndex(of: $0) }.map {
                String("零一二三四五六七八九".distance(from: "零一二三四五六七八九".startIndex, to: $0))
            }.joined())
        }
        return digitGroups(polished).allSatisfy(spoken.contains)
    }

    private static func digitGroups(_ text: String) -> [String] {
        text.replacingOccurrences(of: ",", with: "").split { !($0.isASCII && $0.isNumber) }.map(String.init)
    }
    private static func numeralPhrases(_ text: String) -> [String] {
        text.split { !numerals.contains($0) }.map(String.init)
    }

    // MARK: Tokens

    /// One token per CJK character and per Latin word; any number, however written, is "#".
    static func tokens(_ text: String) -> [String] {
        var out: [String] = []
        var word = "", inNumber = false
        func flush() {
            if !word.isEmpty { out.append(word); word = "" }
            if inNumber { out.append("#"); inNumber = false }
        }
        let chars = Array(text.lowercased())
        for (i, ch) in chars.enumerated() {
            let isDigit = ch.isASCII && ch.isNumber
            // 1.5 and 3:30 are one number.
            let joins = inNumber && ".:：".contains(ch) && i + 1 < chars.count && chars[i + 1].isNumber
            if isDigit || numerals.contains(ch) || joins {
                if !word.isEmpty { flush() }
                inNumber = true
            } else if ch.isASCII, ch.isLetter {
                if inNumber { flush() }
                word.append(ch)
            } else if ch == "'" || ch == "’" {
                continue
            } else if ch == " ", inNumber, i + 1 < chars.count, numerals.contains(chars[i + 1]) {
                continue  // "8 万"
            } else {
                flush()
                if ch.isLetter { out.append(String(ch)) }
            }
        }
        flush()
        return out
    }

    /// Longest common subsequence: which tokens of `a` survive in `b`.
    static func align(_ a: [String], _ b: [String]) -> [Bool] {
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var kept = [Bool](repeating: false, count: a.count)
        var i = 0, j = 0
        while i < a.count, j < b.count {
            // Prefer dropping early tokens: in speech the later version is the one that stays.
            if table[i + 1][j] == table[i][j] { i += 1 } else if a[i] == b[j] { kept[i] = true; i += 1; j += 1 } else { j += 1 }
        }
        return kept
    }
}
