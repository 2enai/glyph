import Foundation
import NaturalLanguage

/// Deterministic clean-up that runs on every result, with or without the language model.
public enum TextNormalizer {
    public static func normalize(_ text: String, spacing: Bool = true) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        s = convertNumbers(s)
        if spacing { s = addSpacing(s) }
        // "0.6 B" is a size, not two words. Two-letter units keep their space: 1.5 GB.
        return replace(s, #"([0-9]) ([BKMGk])(?![A-Za-z0-9-])"#) { $0[1] + $0[2] }
    }

    /// Drops hesitation sounds that carry no meaning. A bare "嗯" or "嗯，好的" is an
    /// answer and stays; 额 is only a sound when punctuation follows (额度, 额外).
    public static func stripFillers(_ text: String) -> String {
        var s = replace(text, "呃+[，,、。… ]*") { _ in "" }
        s = replace(s, "(^|[，。！？,.!?] ?)额+[，,、…]+ *") { $0[1] }
        s = replace(s, "(^|[，。！？] ?)[嗯唔]+[，,、… ]*(?=[^，。！？,.!?]{6,})") { $0[1] }
        // "Um, the call" begins with a capital, and so does "The call".
        s = replace(s, #"(?i)(^|[ ,.?!])((?:(?:um+|uh+|uhm+|erm+)\b(?![-'’])[,.…]* *)+)(\p{L}?)"#) { $0[1] + ($0[2].first!.isUppercase ? $0[3].uppercased() : $0[3]) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Chinese characters, and English words.
    public static func wordCount(_ text: String) -> Int { SpokenToken.scan(text).count }

    /// For people who end a message without a full stop. Question marks, 。。。 and "etc." stay.
    public static func withoutFinalStop(_ text: String) -> String {
        guard let last = text.last, "。.．".contains(last) else { return text }
        let rest = text.dropLast()
        guard let before = rest.last, !"。.．…".contains(before) else { return text }
        let word = rest.split(whereSeparator: \.isWhitespace).last ?? ""
        // a.m. and U.S.
        let initials = word.split(separator: ".", omittingEmptySubsequences: false)
        if last == ".", initials.count > 1 && initials.allSatisfy({ $0.count == 1 && $0.first!.isLetter }) || ["etc", "inc", "ltd", "jr"].contains(word.lowercased()) { return text }
        return String(rest)
    }

    // MARK: Spacing between Chinese and Latin text

    public static func addSpacing(_ text: String) -> String {
        var out = ""
        var previous: Character?
        for ch in text {
            if let p = previous, needsSpace(p, ch) { out.append(" ") }
            out.append(ch)
            previous = ch
        }
        return out
    }

    static func needsSpace(_ a: Character, _ b: Character) -> Bool {
        (isHan(a) && isLatinOrDigit(b)) || (isLatinOrDigit(a) && isHan(b)) || (a == "%" && isHan(b))
    }
    static func isHan(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
    }
    private static func isLatinOrDigit(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }

    /// Whether the script puts spaces between words. Chinese, Japanese, Thai, Lao, Burmese and Khmer
    /// do not, and neither do the marks that go with them.
    static func isSpaced(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return ![0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x2E80...0x312F, 0x3190...0xA4CF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF9F, 0x20000...0x3FFFF]
            .contains { $0.contains(v) }
    }

    /// Whether a space has to come first when `text` goes right behind `previous` in a text field.
    public static func needsSpace(before text: String, after previous: Character, spacing: Bool) -> Bool {
        guard let first = text.first, first.isLetter || first.isNumber else { return false }
        if spacing, needsSpace(previous, first) { return true }
        return isSpaced(first) && isSpaced(previous) && (previous.isLetter || previous.isNumber || ".,!?;:%)”’…".contains(previous))
    }

    // MARK: Spoken numbers

    private static let han = "零〇一二两三四五六七八九十百千"
    /// Units that make it unambiguous that a measurement was dictated. Everyday counters
    /// (个, 点, 次…) stay out: 一个 and 三点 must not become 1个 and 3点.
    private static let units = "毫秒|微秒|秒|分钟|小时|美元|美金|公里|厘米|毫米|公斤|平米|像素|倍|GB|MB|KB|TB|Gbps|Mbps|ms|px|kg|km|GHz|MHz|Hz|fps|tokens|token|B|G|M|K|k"

    static func convertNumbers(_ text: String) -> String {
        var s = text
        // "1.5 G B" -> "1.5 GB": the recognizer spells out some units.
        s = replace(s, #"(?<![A-Za-z])([GMKT]) B(?![A-Za-z])"#) { "\($0[1])B" }
        // 百分之三到五 and 百分之零点几 stay whole.
        s = replace(s, "百分之([\(han)]++)(?!点?几)(?:点([零〇一二三四五六七八九]++))?+(?![到至、](?!百分之)[\(han)])") { g in
            guard let n = number(g[1], g[2]) else { return g[0] }
            return n + "%"
        }
        // 几十分钟 and 一万五千美元 are not 10 and 5000, and 十到十五分钟 is not 十到 15.
        s = replace(s, "(?<![几数点万亿\(han)]|[\(han)][到至、乘])([\(han)]+)(?:点([零〇一二三四五六七八九]+))?(\\s*)(?=(?:\(units))(?![A-Za-z]))") { g in
            // 一秒/一倍 read naturally as they are; 十几, 几百 are not numbers.
            if g[2].isEmpty, g[1].count == 1, g[1] != "十" { return g[0] }
            guard let n = number(g[1], g[2]) else { return g[0] }
            return n + g[3]
        }
        return decimals(s)
    }

    /// 二点五 is 2.5 and 一点五点二 is 1.5.2, wherever nothing else can be meant. 点 also tells the time and
    /// counts reasons, and the digit may belong to what follows: 三点五十, 八点三个人, 这三点一定要做. Those
    /// are left to the model.
    public static func decimals(_ text: String) -> String {
        let one = "[零〇一二三四五六七八九]"
        // The first half leaves percentages alone.
        return replace(text, "百分之[\(han)点]++(?:[到至、][\(han)点]++)?|(?<![\(han)几数第万亿点])([\(han)]++)((?:点\(one)++)++)(?![\(han)点几半])(?=(.{0,8}))") { g in
            let groups = g[2].split(separator: "点").map(String.init)
            guard let last = groups.last, let whole = number(g[1], ""), let value = Int(whole) else { return g[0] }
            let written = ([whole] + groups.map(plain)).joined(separator: ".")
            // Two o'clock is 两点, and the day has 24 hours.
            if g[1] == "二" || value > 24 { return written }
            let next = g[3].first.map { isHan($0) ? String($0) : "" } ?? ""
            // 一起, 一定 and 八卦 are words, 五 before 的 is not.
            guard next.isEmpty || isWord(last.suffix(1) + g[3]) else { return g[0] }
            if value == 0 { return last == "一" && "到过".contains(next) && !next.isEmpty ? g[0] : written }
            // 三点零五 is a time as well.
            if groups.count == 1, last.count == 2, "零〇".contains(last.first!) { return g[0] }
            // Three, one of which: 三点一辆车.
            if last == "一" { return next.isEmpty || "的版和比以左倍万亿".contains(next) ? written : g[0] }
            let counts = "个位名人号楼分刻".contains(next) && !next.isEmpty
            return counts && !["个小时", "个钟头", "个月", "个星期", "个百分点", "个亿"].contains(where: g[3].hasPrefix) ? g[0] : written
        }
    }

    /// Whether the first character is a word of its own.
    private static func isWord(_ text: String) -> Bool {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.simplifiedChinese)
        tokenizer.string = text
        return text.distance(from: text.startIndex, to: tokenizer.tokenRange(at: text.startIndex).upperBound) == 1
    }

    private static let digits: [Character: Int] = [
        "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]
    /// 一四 -> "14"
    private static func plain(_ spoken: String) -> String { spoken.compactMap { digits[$0].map(String.init) }.joined() }

    /// 两百五十 + 五 -> "250.5"
    static func number(_ whole: String, _ fraction: String) -> String? {
        let scales: [Character: Int] = ["十": 10, "百": 100, "千": 1000]
        var value = 0
        if whole.contains(where: { scales[$0] != nil }) {
            var current: Int?
            var lastScale = 10_000
            var sawZero = false
            for ch in whole {
                if let scale = scales[ch] {
                    guard scale < lastScale else { return nil }
                    value += (current ?? 1) * scale
                    current = nil
                    lastScale = scale
                    sawZero = false
                } else if let d = digits[ch] {
                    guard current == nil else { return nil }
                    if d == 0 { sawZero = true } else { current = d }
                }
            }
            // 两百五 means 250, 两百零五 means 205.
            if let c = current { value += lastScale == 10 || sawZero || lastScale == 10_000 ? c : c * lastScale / 10 }
        } else {
            // 七八秒 is seven or eight.
            guard whole.count != 2, let v = Int(plain(whole)) else { return nil }
            value = v
        }
        guard !fraction.isEmpty else { return String(value) }
        return "\(value)." + plain(fraction)
    }

    private static func replace(_ s: String, _ pattern: String, _ transform: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return s }
        let ns = s as NSString
        var out = "", cursor = 0
        for m in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            out += transform((0..<m.numberOfRanges).map {
                m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0))
            })
            cursor = m.range.location + m.range.length
        }
        return out + ns.substring(from: cursor)
    }
}

/// Decides whether a transcript is worth a trip through the language model. Clean speech
/// is not: skipping it saves half a second and cannot introduce mistakes.
public enum PolishGate {
    private static let cues = try! NSRegularExpression(pattern: [
        #"[呃嗯唔]|(?<![\u4e00-\u9fff])额"#, #"(?i)\b(um+|uh+|er+|you know|i mean)\b"#,
        #"那个[，,、 ]?那个|就是[，,、 ]?就是|然后[，,、 ]?然后"#, #"就是说|怎么说呢"#, #"(?:就是|那个).{1,20}(?:就是|那个)"#,
        // The same word or phrase twice in a row, optionally with a comma between.
        #"(?<phrase>[\u4e00-\u9fff]{2,6})[，,、 ]?\k<phrase>"#, #"(?<char>[我你他这那在是就要把])\k<char>"#,
        #"(?i)\b(?<word>\w+(?: \w+){0,2})[, ]+\k<word>\b"#,
        #"[零一二两三四五六七八九十]+点(?:[零一二三四五六七八九十]+|半)"#,
    ].joined(separator: "|"))

    /// Splits after sentence-ending punctuation, keeping it. Each sentence is judged and
    /// tidied on its own, so one the model mishandles cannot spoil the others.
    public static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, ch) in chars.enumerated() {
            current.append(ch)
            let next = i + 1 < chars.count ? chars[i + 1] : nil
            // A Latin period only ends a sentence before a space: 3.5 and README.md do not.
            let ends = "。！？!?\n".contains(ch) ? !(next.map { "。！？!?”」）)".contains($0) } ?? false) : ch == "." && next == " "
            if ends { out.append(current); current = "" }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    private static let questions = try! NSRegularExpression(pattern:
        #"[吗么呢谁哪几]|怎|多少|(.)不\1|是否|(?i:^\s*(?:is|are|am|was|were|do|does|did|can|could|will|would|should|shall|have|has|who|what|when|where|which|why|how)\b)"#)
    private static func hit(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// The recognizer likes to end a sentence right before a correction: 周五开会啊？不对，是周一.
    /// On its own the second half means nothing, so the model gets both halves as one sentence.
    /// After a real question it is an answer, and both stay.
    static func takesBack(_ sentence: String, previous: String) -> Bool {
        guard let end = previous.last(where: { !$0.isWhitespace }) else { return false }
        let before = SpokenToken.scan(previous), all = before + SpokenToken.scan(sentence)
        guard let found = SpokenCorrection.find(in: all).first(where: { $0.marker.lowerBound <= before.count && before.count < $0.marker.upperBound })
        else { return false }
        guard "？?".contains(end) else { return true }
        // 不对 and 不是 also answer a question. No wait and 说错了 do not.
        let said = all[found.marker].map(\.text).joined()
        let isAnswer = ["不对", "不是", "nono"].contains(said)
        return said != "不是" && (!hit(questions, previous) || !isAnswer && !found.isLoose)
    }

    /// A sentence, together with the corrections that follow it.
    public struct Passage: Equatable {
        /// The text as recognized.
        public var spoken: String
        /// The same as one sentence, for the model.
        public var body: String
        public var needsPolish: Bool
        /// The speaker seems to take something back.
        public var hasCorrection = false
    }

    /// What the model is asked to do. A small model does one thing at a time far better than both.
    public enum Step: CaseIterable, Sendable { case correct, tidy }

    public static func passages(_ text: String) -> [Passage] {
        var out: [Passage] = []
        for sentence in sentences(text) {
            let body = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            if let last = out.last, takesBack(sentence, previous: last.spoken) {
                let start = String(last.body.reversed().drop { "。！？!?. ".contains($0) }.reversed())
                let comma = start.last?.isASCII == true ? ", " : "，"
                out[out.count - 1] = Passage(spoken: last.spoken + sentence, body: start + comma + body, needsPolish: true)
            } else {
                out.append(Passage(spoken: sentence, body: body, needsPolish: needsPolish(body)))
            }
        }
        return out.map { passage in
            var passage = passage
            passage.hasCorrection = !SpokenCorrection.find(in: SpokenToken.scan(passage.body)).isEmpty
            passage.needsPolish = passage.needsPolish || passage.hasCorrection
            return passage
        }
    }

    /// Runs the passages that need it through `model`. Where it changed too much, the text
    /// stays as spoken.
    public static func tidy(_ text: String, with model: (Step, String) -> String?) -> String {
        passages(text).map { passage in
            let spoken = passage.spoken, isJoined = sentences(spoken).count > 1
            func ask(_ step: Step, _ body: String) -> (text: String, isCorrected: Bool)? {
                guard let answer = model(step, body), answer != body else { return nil }
                let verdict = PolishGuard.judge(raw: body, polished: answer)
                return verdict == .refused ? nil : (answer, verdict == .corrected)
            }
            var best: String?
            if passage.hasCorrection, let answer = ask(.correct, passage.body), answer.isCorrected || !isJoined {
                best = needsPolish(answer.text) ? ask(.tidy, answer.text)?.text ?? answer.text : answer.text
            } else if passage.needsPolish, let answer = ask(.tidy, passage.body), answer.isCorrected || !isJoined {
                best = answer.text
            } else if isJoined {
                // Nothing was taken back after all, so they are sentences of their own.
                return sentences(spoken).map { sentence in
                    let body = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
                    return needsPolish(body) ? ask(.tidy, body).map { replacing(sentence, with: $0.text) } ?? sentence : sentence
                }.joined()
            }
            return best.map { replacing(spoken, with: $0) } ?? spoken
        }.joined()
    }

    /// Keeps the space or line break that separated it from its neighbours.
    private static func replacing(_ spoken: String, with text: String) -> String {
        let lead = spoken.prefix { $0.isWhitespace }, trail = spoken.reversed().prefix { $0.isWhitespace }
        return lead + text + String(trail.reversed())
    }

    public static func needsPolish(_ text: String) -> Bool {
        // A sentence this long nearly always has something to tidy, or lacks punctuation.
        if TextNormalizer.wordCount(text) > 60 { return true }
        return cues.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
}
