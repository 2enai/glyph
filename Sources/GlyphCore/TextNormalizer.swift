import Foundation

/// Deterministic clean-up that runs on every result, with or without the language model.
public enum TextNormalizer {
    public static func normalize(_ text: String, spacing: Bool = true) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        s = convertNumbers(s)
        if spacing { s = addSpacing(s) }
        // "0.6 B" is a size, not two words. Two-letter units keep their space: 1.5 GB.
        return replace(s, #"([0-9]) ([BKMGk])(?![A-Za-z])"#) { $0[1] + $0[2] }
    }

    /// Drops hesitation sounds that carry no meaning. A bare "嗯" or "嗯，好的" is an
    /// answer and stays; 额 is only a sound when punctuation follows (额度, 额外).
    public static func stripFillers(_ text: String) -> String {
        var s = replace(text, "呃+[，,、。… ]*") { _ in "" }
        s = replace(s, "(^|[，。！？,.!?] ?)额+[，,、…]+ *") { $0[1] }
        s = replace(s, "(^|[，。！？] ?)[嗯唔]+[，,、… ]*(?=[^，。！？,.!?]{6,})") { $0[1] }
        s = replace(s, #"(?i)(^|[ ,.?!])(?:um+|uh+|uhm+|erm+)\b[,.]? *"#) { $0[1] }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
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

    private static func needsSpace(_ a: Character, _ b: Character) -> Bool {
        (isHan(a) && isLatinOrDigit(b)) || (isLatinOrDigit(a) && isHan(b)) || (a == "%" && isHan(b))
    }
    private static func isHan(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
    }
    private static func isLatinOrDigit(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }

    // MARK: Spoken numbers

    private static let han = "零〇一二两三四五六七八九十百千"
    /// Units that make it unambiguous that a measurement was dictated. Everyday counters
    /// (个, 点, 次…) stay out: 一个 and 三点 must not become 1个 and 3点.
    private static let units = "毫秒|微秒|秒|分钟|小时|美元|美金|公里|厘米|毫米|公斤|平米|像素|倍|GB|MB|KB|TB|Gbps|Mbps|ms|px|kg|km|GHz|MHz|Hz|fps|tokens|token|B|G|M|K|k"

    static func convertNumbers(_ text: String) -> String {
        var s = text
        // "1.5 G B" -> "1.5 GB": the recognizer spells out some units.
        s = replace(s, #"(?<![A-Za-z])([GMKT]) B(?![A-Za-z])"#) { "\($0[1])B" }
        s = replace(s, "百分之([\(han)]+)(?:点([零〇一二三四五六七八九]+))?") { g in
            guard let n = number(g[1], g[2]) else { return g[0] }
            return n + "%"
        }
        s = replace(s, "([\(han)]+)(?:点([零〇一二三四五六七八九]+))?(\\s*)(?=(?:\(units))(?![A-Za-z]))") { g in
            // 一秒/一倍 read naturally as they are; 十几, 几百 are not numbers.
            if g[2].isEmpty, g[1].count == 1, g[1] != "十" { return g[0] }
            guard let n = number(g[1], g[2]) else { return g[0] }
            return n + g[3]
        }
        return s
    }

    /// 两百五十 + 五 -> "250.5"
    static func number(_ whole: String, _ fraction: String) -> String? {
        let digits: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
        ]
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
            guard let v = Int(whole.compactMap { digits[$0].map(String.init) }.joined()) else { return nil }
            value = v
        }
        guard !fraction.isEmpty else { return String(value) }
        return "\(value)." + fraction.compactMap { digits[$0].map(String.init) }.joined()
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
        #"[呃嗯额唔]"#, #"(?i)\b(um+|uh+|er+|you know|i mean)\b"#,
        #"那个[，,、 ]?那个|就是[，,、 ]?就是|然后[，,、 ]?然后"#, #"就是说|怎么说呢"#, #"(?:就是|那个).{1,20}(?:就是|那个)"#,
        // A correction is set off from the sentence. 颜色不对 and 不是我不想去 are not corrections.
        #"[啊哦噢呃][，,]?\s*不"#, #"[，,]\s*(?:不对|不是|不不+|说错了?|错了)[，,]"#, #"我是说|重新说|更正一下"#,
        #"(?i)\b(?:no wait|scratch that)\b|, sorry,"#,
        // The same word or phrase twice in a row, optionally with a comma between.
        #"(?<phrase>[\u4e00-\u9fff]{2,6})[，,、 ]?\k<phrase>"#, #"(?<char>[我你他这那在是就要把])\k<char>"#,
        #"(?i)\b(?<word>\w+(?: \w+)?)[, ]+\k<word>\b"#,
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

    public static func needsPolish(_ text: String) -> Bool {
        // Long dictation nearly always has something to tidy, or lacks punctuation.
        if text.count > 60 { return true }
        return cues.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
}
