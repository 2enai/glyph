import Foundation

/// Checks that a language model only tidied the dictated text.
///
/// Small models sometimes answer a dictated question, translate a word, or drop a clause.
/// The guard aligns both texts and demands a reason for every difference: what is gone must be a
/// hesitation, a repetition or something the speaker took back, and nothing may be new.
/// Otherwise the caller keeps the original words.
public enum PolishGuard {
    private static let negations = SpokenCorrection.denials
    /// May come or go without changing what is said.
    private static let particles = Set("的得地了着就都那这是在吧呢啊呀嘛".map(String.init) + ["a", "an", "the", "to", "of", "and"])

    /// 我给客户发邮件 and 我给客户发了邮件 are not the same.
    private static let harmless = Set("的得地着就在吧呢啊呀嘛".map(String.init) + ["a", "an", "the", "to", "of", "and"])
    /// Said twice in a row, these are a stutter. 拼多多, 看看 and 慢慢 are not.
    private static let stutters = Set("我你他她它这那在是就要把们会有想的".map(String.init))
    /// Hesitations only when a pause follows: 你说得对, 对我们来说, it looks like rain.
    private static let words = SpokenCorrection.phrases("对", "你知道", "well", "like", "you know")
    private static let openers = SpokenCorrection.phrases("so", "ok", "okay", "的话")
    /// What the recognizer mixes up.
    private static let homophones = ["的得地", "做作", "像象", "以已", "帐账", "坐座"].map { Set($0.map(String.init)) }

    public enum Verdict {
        /// Something is new, missing or different.
        case refused
        case tidied
        /// Also carries out a correction.
        case corrected
    }
    public static func accepts(raw: String, polished: String) -> Bool { judge(raw: raw, polished: polished) != .refused }

    public static func judge(raw: String, polished: String) -> Verdict {
        let spoken = SpokenToken.scan(raw)
        let tidied = SpokenToken.scan(polished), a = spoken.map(\.text), b = tidied.map(\.text)
        guard !a.isEmpty, !b.isEmpty else { return a.isEmpty && b.isEmpty ? .tidied : .refused }
        guard signs(raw) == signs(polished) else { return .refused }

        let corrections = resolved(SpokenCorrection.find(in: spoken), spoken)
        var partner = align(a, b)
        // The 不 of 不对 is not the one of 不去.
        var words = a
        for correction in corrections where correction.marker.contains(where: { partner[$0] == nil }) {
            for i in correction.marker { words[i] = "" }
        }
        if words != a { partner = align(words, b) }
        // 不是我不想去 and 不是，我不想去 are opposites.
        for case let (i, j?) in partner.enumerated() where i + 1 < a.count && j + 1 < b.count && spoken[i].ends != tidied[j].ends {
            if ["不", "没", "别"].contains(a[i]) || a[i] == "是" && i > 0 && a[i - 1] == "不" { return .refused }
            // 不用，我来改
            if i > 0, negations.contains(a[i - 1]), ["用", "要", "会", "有", "行", "能", "必", "好"].contains(a[i]), i == 1 || spoken[i - 2].ends { return .refused }
        }
        let isKept = partner.map { $0 != nil }
        // A question stays one. Only what is taken back may lose its mark.
        let final = Array(raw)[(corrections.map(\.marker.upperBound).max().map { spoken[$0 - 1].place.upperBound } ?? 0)...]
        if polished.count(where: { "？?".contains($0) }) < final.count(where: { "？?".contains($0) }) { return .refused }
        var isExplained = isKept
        var isKnown = [Bool](repeating: false, count: b.count)
        for case let j? in partner { isKnown[j] = true }

        var isCorrected = false
        for correction in corrections {
            let isFromBefore = Set(partner[..<correction.marker.lowerBound].compactMap { $0 })
            guard let place = find(Array(a[correction.content]), in: b, over: isFromBefore),
                  correction.marker.contains(where: { !isKept[$0] }),
                  correction.number.map({ !isKept[$0] }) ?? true,
                  !saysTheSame(correction, a, isKept), !keepsDenial(correction, a, isKept), !losesDenial(correction, a, b, isKept),
                  // Something must be gone. "I'm free on Friday. Sorry, on Monday I'm busy" takes nothing back.
                  (correction.from..<correction.marker.lowerBound).contains(where: { i in
                      !isKept[i] && !particles.contains(a[i]) && !SpokenCorrection.isWordless(a[i...i]) && b.count(where: { $0 == a[i] }) <= a[correction.right.lowerBound...].count(where: { $0 == a[i] })
                  }),
                  // 我三点到，他四点到，不对，我五点到 says nothing about him.
                  clauses(spoken, correction.from..<correction.marker.lowerBound, without: isKept) <= clauses(spoken, correction.right.lowerBound..<a.count),
                  // A few words are taken back, not everything said so far.
                  (correction.from..<correction.marker.lowerBound).count(where: { !isKept[$0] }) <= (correction.isLoose ? correction.right.count + 2 : 2 * max(4, correction.right.count)),
                  !correction.isLoose || a[..<correction.marker.lowerBound].indices.contains(where: { isKept[$0] && !SpokenCorrection.isWordless(a[$0...$0]) })
            else { continue }
            isCorrected = true
            // What replaces it has to be there in full.
            let isThere = Set(place.map { b[$0] })
            for i in correction.from..<correction.right.upperBound where i < correction.content.lowerBound || isThere.contains(a[i]) { isExplained[i] = true }
            for j in place { isKnown[j] = true }
            // Words that moved: 五百个用户，不对，六百 may become 六百个用户.
            let moved = (correction.from..<correction.marker.lowerBound).filter { !isKept[$0] && !a[$0].hasPrefix("#") }.map { a[$0] }
            for word in a[correction.right.lowerBound..<correction.content.lowerBound] + moved {
                if let j = b.indices.first(where: { !isKnown[$0] && b[$0] == word }) { isKnown[j] = true }
            }
        }

        // "Use GPT, I mean use Claude" is not "use GPT, use Claude".
        if corrections.contains(where: { !$0.isLoose && $0.marker.allSatisfy { !isExplained[$0] } }) { return .refused }

        let letters = Array(raw)
        var loose: [Int] = []
        var start = 0
        while start < a.count {
            guard !isExplained[start] else { start += 1; continue }
            var end = start
            while end < a.count, !isExplained[end] { end += 1 }
            // 一步一步来 is not a stutter.
            if (start..<end).contains(where: { spoken[$0].isNumber && !spoken[$0].ends }), !spoken[end - 1].ends { return .refused }
            // 三到五天 may become 3-5 天.
            if end - start == 1, ["到", "至"].contains(a[start]), start > 0, end < a.count, spoken[start - 1].isNumber, spoken[end].isNumber,
               let i = partner[start - 1], partner[end] == i + 1 { start = end; continue }
            // 你告诉李娜，李娜告诉王磊: without the second name the pause would still be there.
            let isRepeat = { (kept: Int, last: Int) in partner[kept].map { !tidied[$0].ends || spoken[last].ends } ?? true }
            guard isTidying(spoken, a, start..<end, &loose, isRepeat) else { return .refused }
            start = end
        }
        // The recognizer mixes up 做 and 作, and the model may put that right.
        var added = 0
        for (j, word) in b.enumerated() where !isKnown[j] {
            // Only in the same place. 发给法务，抄送财务 must not come out the other way round.
            let before = partner.lastIndex { $0.map { $0 < j } ?? false } ?? -1
            let after = partner.firstIndex { $0.map { $0 > j } ?? false } ?? a.count
            if let i = loose.firstIndex(where: { before < $0 && $0 < after && isHomophone(a[$0], word) }) {
                loose.remove(at: i)
            } else if !corrections.isEmpty, word == "and" {
                return .refused  // sugar, I mean flour is not sugar and flour
            } else if harmless.contains(word), !(j > 0 && negations.contains(b[j - 1])), !(j + 1 < b.count && negations.contains(b[j + 1])) {
                added += 1
            } else { return .refused }
        }
        let isFine = added <= max(1, b.count / 10) && loose.allSatisfy { i in
            // 不都同意 is not 不同意, 有没有空 is not 没有空, and option A is not an article.
            particles.contains(a[i]) && (a[i] != "是" || isCorrected) && !(i > 0 && negations.contains(a[i - 1])) && !(i + 1 < a.count && negations.contains(a[i + 1]))
                && !(a[i] == "a" && i > 0 && !spoken[i - 1].ends && letters[spoken[i].place.lowerBound] == "A")
        }
        return !isFine ? .refused : isCorrected ? .corrected : .tidied
    }

    /// 我不去上海，我是说，我去北京 must not become 我不去北京.
    private static func keepsDenial(_ it: SpokenCorrection, _ a: [String], _ isKept: [Bool]) -> Bool {
        guard !a[it.right].contains(where: negations.contains) else { return false }
        let anchor = a[..<it.marker.lowerBound].lastIndex(of: a[it.content.lowerBound]) ?? it.from
        return (max(0, min(it.from, anchor) - 1)..<max(anchor, it.from)).contains { isKept[$0] && negations.contains(a[$0]) }
    }

    /// 我们周五不开会，不对，下周一: there is still no meeting.
    private static func losesDenial(_ it: SpokenCorrection, _ a: [String], _ b: [String], _ isKept: [Bool]) -> Bool {
        let right = a[it.right]
        return !right.contains(where: negations.contains) && (it.from..<it.marker.lowerBound).contains {
            negations.contains(a[$0]) && !isKept[$0] && $0 + 1 < it.marker.lowerBound && b.contains(a[$0 + 1]) && !right.contains(a[$0 + 1])
        }
    }

    /// How many clauses there are in `range`, or how many of them lost something.
    private static func clauses(_ tokens: [SpokenToken], _ range: Range<Int>, without isKept: [Bool]? = nil) -> Int {
        var count = 0, isHit = false
        for i in range {
            isHit = isHit || isKept.map { !$0[i] && !SpokenCorrection.isWordless([tokens[i].text]) } ?? true
            if isHit, tokens[i].ends || i + 1 == range.upperBound { count += 1; isHit = false }
        }
        return count
    }

    /// Minus signs and currencies are no tokens.
    private static func signs(_ text: String) -> [String] {
        let chars = Array(text)
        return chars.indices.filter { i in
            if "$¥€£".contains(chars[i]) { return true }
            guard chars[i] == "-", i + 1 < chars.count, chars[i + 1].isNumber else { return false }
            // Not GPT-5, 3-4 and 5%-10%.
            return i == 0 || !(chars[i - 1].isASCII && chars[i - 1] != " " || SpokenNumber.isDigit(chars[i - 1]))
        }.map { String(chars[$0]) }.sorted()
    }

    /// 别买了，不对，还是买吧: the right version was there before. Then it takes back the 别, or
    /// something else that nobody can tell.
    private static func saysTheSame(_ it: SpokenCorrection, _ a: [String], _ isKept: [Bool]) -> Bool {
        var words = a[it.content]
        while let word = words.last, particles.contains(word) { words.removeLast() }
        guard !words.isEmpty, it.marker.lowerBound >= words.count,
              let k = (0...(it.marker.lowerBound - words.count)).last(where: { a[$0..<($0 + words.count)] == words }) else { return false }
        return !(k > 0 && negations.contains(a[k - 1]) && !isKept[k - 1])
    }

    /// 周五，不对，周六，不对，周日: only the last one has to be there.
    private static func resolved(_ all: [SpokenCorrection], _ tokens: [SpokenToken]) -> [SpokenCorrection] {
        var out: [SpokenCorrection] = []
        for var correction in all.reversed() {
            if let next = out.last, next.marker.lowerBound == correction.right.upperBound { (correction.right, correction.content) = (next.right, next.content) }
            out.append(correction)
        }
        return out
    }

    /// Whether removing `run` from `all` is something a tidy-up may do. A single word that is
    /// neither goes to `loose`.
    private static func isTidying(_ spoken: [SpokenToken], _ all: [String], _ run: Range<Int>, _ loose: inout [Int], _ isRepeat: (Int, Int) -> Bool) -> Bool {
        for i in run {
            if let n = SpokenCorrection.prefix(words, all[i..<run.upperBound]), !spoken[i + n - 1].ends { return false }
            // So, okay: not in "is Friday okay for you".
            if SpokenCorrection.prefix(openers, all[i..<run.upperBound]) != nil, i > 0, !spoken[i - 1].ends, i == run.lowerBound { return false }
        }
        // 这个给张伟，那个给李娜
        if all[run].contains(where: { ["这", "那"].contains($0) }), !spoken[run.upperBound - 1].ends,
           all.indices.dropLast().contains(where: { all[$0] == "这" && all[$0 + 1] == "个" }), all.indices.dropLast().contains(where: { all[$0] == "那" && all[$0 + 1] == "个" }) { return false }
        // 先别删那个
        if ["那个", "这个"].contains(all[run].joined()), run.lowerBound > 0, !spoken[run.lowerBound - 1].ends {
            let clause = (spoken[..<run.lowerBound].lastIndex(where: \.ends) ?? -1) + 1
            if run.upperBound == all.count || spoken[run.upperBound - 1].ends && all[clause..<run.lowerBound].contains(where: negations.contains) { return false }
        }
        let pauses = spoken[run].contains(where: \.ends) || run.lowerBound > 0 && spoken[run.lowerBound - 1].ends
        let removed = Array(all[run])
        let rest = withoutFillers(removed)
        if rest.isEmpty { return true }
        // A stutter: the same words stand right before or right after.
        if rest.count > 1, run.upperBound < all.count, stutters.contains(rest[0]), rest.allSatisfy({ $0 == all[run.upperBound] }) { return true }
        for words in [removed, rest] {
            let n = words.count
            // 能不能, 拼多多
            if !pauses, words.contains(where: negations.contains) || n == 1 && words[0].first?.isASCII == false && !stutters.contains(words[0]) { continue }
            if run.upperBound + n <= all.count, Array(all[run.upperBound..<(run.upperBound + n)]) == words, isRepeat(run.upperBound + n - 1, run.upperBound + n - 1) { return true }
            if run.lowerBound >= n, Array(all[(run.lowerBound - n)..<run.lowerBound]) == words, isRepeat(run.lowerBound - 1, run.upperBound - 1) { return true }
        }
        guard rest.count == 1, !rest[0].hasPrefix("#"), !negations.contains(rest[0]) else { return false }
        loose += run.filter { all[$0] == rest[0] }.prefix(1)
        return true
    }

    private static func withoutFillers(_ words: [String]) -> [String] {
        var out: [String] = []
        var rest = words[...]
        while let word = rest.first {
            if let n = SpokenCorrection.prefix(SpokenCorrection.fillers, rest) { rest = rest.dropFirst(n) } else { out.append(word); rest = rest.dropFirst() }
        }
        return out
    }

    /// Where the beginning of `words` stands in `text`, leaving out hesitations and stutters. What
    /// was said before may stand in between: 我们六点半集合 in 我们晚上六点半在楼下集合.
    private static func find(_ words: [String], in text: [String], over before: Set<Int>) -> [Int]? {
        var wanted = withoutFillers(words)
        // 上上个月 is not a stutter.
        for n in 1...4 where wanted.count >= 2 * n && Array(wanted[0..<n]) == Array(wanted[n..<(2 * n)]) && (n > 1 || stutters.contains(wanted[0]) || wanted[0].first!.isASCII) { wanted.removeFirst(n) }
        wanted = Array(wanted.prefix(8))
        guard !wanted.isEmpty else { return nil }
        // The last place: earlier ones may belong to what was said before.
        return text.indices.reversed().lazy.compactMap { start -> [Int]? in
            var i = start, places: [Int] = []
            while i < text.count, places.count < wanted.count {
                if text[i] == wanted[places.count] {
                    places.append(i)
                    i += 1
                } else if !places.isEmpty, before.contains(i) {
                    i += 1
                } else if !places.isEmpty, let n = SpokenCorrection.prefix(SpokenCorrection.fillers, text[i...]) {
                    i += n
                } else { return nil }
            }
            return places.count == wanted.count ? places : nil
        }.first
    }

    private static func isHomophone(_ a: String, _ b: String) -> Bool { homophones.contains { $0.contains(a) && $0.contains(b) } }

    /// Longest common subsequence: where each token of `a` ends up in `b`, if it survives.
    static func align(_ a: [String], _ b: [String]) -> [Int?] {
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var partner = [Int?](repeating: nil, count: a.count)
        var i = 0, j = 0
        while i < a.count, j < b.count {
            // Prefer dropping early tokens: in speech the later version is the one that stays.
            if table[i + 1][j] == table[i][j] { i += 1 } else if a[i] == b[j] { partner[i] = j; i += 1; j += 1 } else { j += 1 }
        }
        return partner
    }
}
