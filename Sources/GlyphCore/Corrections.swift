import Foundation
import NaturalLanguage

/// Something the recognizer keeps getting wrong, and what it should have been.
public struct Correction: Codable, Hashable, Sendable {
    public var heard: String
    public var meant: String
    public init(heard: String, meant: String) {
        self.heard = heard
        self.meant = meant
    }
}

/// Learns from the words somebody corrects, and corrects them from then on. Plain code, no model:
/// what was agreed on happens every time, and nothing else does.
public enum Corrections {
    // MARK: Applying

    /// With `spacing`, corrected words are set off from Chinese or Latin text next to them,
    /// but the words themselves stay exactly as the user wrote them.
    public static func apply(_ corrections: [Correction], to text: String, spacing: Bool = false) -> String {
        // All at once, longest first, so that no correction works on the result of another.
        let rules = corrections.sorted { $0.heard.count > $1.heard.count }
            .compactMap { rule in pattern(for: rule.heard).map { (rule, $0) } }
        guard !rules.isEmpty,
              let regex = try? NSRegularExpression(
                pattern: rules.map { "(\($0.1))" }.joined(separator: "|"), options: .caseInsensitive) else { return text }
        var out = "", cursor = text.startIndex
        /// Adds text and settles the space between it and what is there already.
        func append(_ next: Substring, closingUp: Bool) {
            guard let first = next.first(where: { $0 != " " }), !out.isEmpty else { out += next; return }
            let isApart = next.first == " " || out.last == " "
            if isApart, closingUp, isHan(first), let last = out.last(where: { $0 != " " }), isHan(last) {
                while out.last == " " { out.removeLast() }
                out += next.drop { $0 == " " }
            } else {
                // Two Latin words never touch, but a Chinese mishearing touches its neighbours.
                if !isApart, spacing && TextNormalizer.needsSpace(out.last!, first) || isLatin(out.last!) && isLatin(first) { out += " " }
                out += next
            }
        }
        var closesUp = false
        let words = NLTokenizer(unit: .word)
        words.string = text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let i = rules.indices.first(where: { match.range(at: $0 + 1).location != NSNotFound }),
                  let range = Range(match.range, in: text),
                  // An e is not a part of é, even where that is stored as two characters.
                  String.Index(range.lowerBound, within: text) != nil, String.Index(range.upperBound, within: text) != nil else { continue }
            let rule = rules[i].0
            if isAlreadyRight(rule, before: text[..<range.lowerBound], after: text[range.upperBound...])
                || isAcrossWords(range, of: text, words) { continue }
            append(text[cursor..<range.lowerBound], closingUp: closesUp)
            // The spaces around Tony have no place around 托尼.
            append(rule.meant[...], closingUp: !isHan(text[range.lowerBound]))
            closesUp = !isHan(text[text.index(before: range.upperBound)])
            cursor = range.upperBound
        }
        append(text[cursor...], closingUp: closesUp)
        return out
    }

    /// Whole words only, and the space between Chinese and Latin text may or may not be there.
    private static func pattern(for heard: String) -> String? {
        let words = tokens(heard)
        guard let first = words.first, let last = words.last, words.contains(where: { !$0.isPunctuation }) else { return nil }
        // js is not a word in Node.js, nor cloud in cloud-native, nor don in don't. But Cod's is a Cod.
        var out = first.isWord ? #"(?<![\p{Latin}\p{N}])(?<![\p{Latin}\p{N}][.\-_@'’])"# : ""
        for (i, word) in words.enumerated() {
            if i > 0 { out += word.isWord && words[i - 1].isWord ? #"\s+"# : #"\s*"# }
            out += NSRegularExpression.escapedPattern(for: String(word.text))
        }
        return out + (last.isWord ? #"(?![\p{Latin}\p{N}+#]|[.\-_@][\p{Latin}\p{N}]|['’](?!s(?!\p{Latin}))\p{Latin})"# : "")
    }

    /// Chinese has no spaces, so a short word also turns up where two others meet: 在线 in 现在线上.
    /// Longer ones do not, and a tokenizer cuts through names it has never seen.
    private static func isAcrossWords(_ range: Range<String.Index>, of text: String, _ words: NLTokenizer) -> Bool {
        guard text[range].count <= 2, text[range].allSatisfy(isHan) else { return false }
        return [range.lowerBound, range.upperBound].contains { edge in
            guard edge > text.startIndex, edge < text.endIndex, isHan(text[edge]), isHan(text[text.index(before: edge)]) else { return false }
            return words.tokenRange(at: edge).lowerBound < edge
        }
    }

    /// "Cloud" to "Cloud Code" must leave a "Cloud Code" that was heard right alone.
    private static func isAlreadyRight(_ rule: Correction, before: Substring, after: Substring) -> Bool {
        guard let inside = rule.meant.range(of: rule.heard, options: .caseInsensitive) else { return false }
        let head = rule.meant[..<inside.lowerBound], tail = rule.meant[inside.upperBound...]
        guard !(head.isEmpty && tail.isEmpty) else { return false }
        return starts(before.reversed(), with: head.reversed()) && starts(after[...], with: tail[...])
    }

    /// Whatever the spaces, but not in the middle of a word: "server" does not start with the s of Windows.
    private static func starts(_ text: some Collection<Character>, with part: some Collection<Character>) -> Bool {
        var rest = text[...], last: Character?
        for c in part where c != " " {
            rest = rest.drop { $0 == " " }
            guard let next = rest.popFirst(), next.lowercased() == c.lowercased() else { return false }
            last = c
        }
        guard let last, let next = rest.first else { return true }
        return !(isLatin(last) && isLatin(next) || last.isNumber && next.isNumber)
    }

    /// Adds a correction. The newest one for a word counts, and correcting a word to itself
    /// means to leave it alone from now on.
    public static func adding(_ new: Correction, to old: [Correction]) -> [Correction] {
        ([new] + old.filter { !same($0.heard, new.heard) }).filter { $0.heard != $0.meant }
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    // MARK: Learning

    /// What there is to learn from an edit. Nothing, if the sentence was rewritten rather than corrected.
    ///
    /// `raw` is the sentence before any of the `known` corrections. When the edited word came from
    /// one of them, it is that one which was wrong. Taking it back is a correction to the same word.
    /// Nothing is ever learned about a word that is not in `raw`, because it was never heard.
    public static func learnable(
        from before: String, to after: String, raw: String? = nil, known: [Correction] = [], vocabulary: [String] = []
    ) -> [Correction] {
        let old = tokens(before), new = tokens(after)
        let raw = raw ?? before, corrected = apply(known, to: raw)
        // A short one does nothing where a longer one takes its place.
        let used = known.filter { rule in apply([rule], to: raw) != raw && apply(known.filter { $0 != rule }, to: raw) != corrected }
        var found: [Correction] = [], others = 0
        for (a, b) in changes(from: old, to: new) {
            let a = trimmed(old, a), b = trimmed(new, b)
            guard !(a.isEmpty && b.isEmpty) else { continue }
            if var lesson = correction(old, a, new, b, after, vocabulary) {
                if let revised = revision(of: used, old, a, new, b) {
                    lesson = revised
                } else if [before, raw].contains(where: { apply([lesson], to: $0) == $0 }) {
                    // Cut out in the wrong place, like 李明 from 小李明天. It would not even help here.
                    others += 1
                    continue
                }
                if !found.contains(lesson) { found.append(lesson) }
            } else { others += 1 }
        }
        guard found.count + others <= 3 else { return [] }
        return found.filter { !known.contains($0) }
    }

    /// The new meaning for the correction that put the edited word there, if one did.
    private static func revision(
        of used: [Correction], _ old: [Token], _ a: Range<Int>, _ new: [Token], _ b: Range<Int>
    ) -> Correction? {
        var found: [Correction] = []
        for rule in used {
            let put = tokens(rule.meant)
            for start in old.indices where start <= a.lowerBound && start + put.count >= a.upperBound && start + put.count <= old.count {
                let left = a.lowerBound - start, right = start + put.count - a.upperBound
                guard zip(old[start...], put).allSatisfy({ same(String($0.text), String($1.text)) }),
                      b.lowerBound >= left, b.upperBound + right <= new.count,
                      zip(old[start..<a.lowerBound], new[(b.lowerBound - left)...]).allSatisfy({ $0.text == $1.text }),
                      zip(old[a.upperBound..<a.upperBound + right], new[b.upperBound...]).allSatisfy({ $0.text == $1.text }) else { continue }
                let meant = text(new[b.lowerBound - left..<b.upperBound + right])
                found.append(Correction(heard: rule.heard, meant: same(meant, rule.heard) ? rule.heard : meant))
            }
        }
        return found.first { $0.heard == $0.meant } ?? found.first
    }

    /// The places that differ.
    private static func changes(from old: [Token], to new: [Token]) -> [(Range<Int>, Range<Int>)] {
        var gone = Set<Int>(), added = Set<Int>()
        for change in new.map(\.text).difference(from: old.map(\.text)) {
            switch change {
            case .remove(let i, _, _): gone.insert(i)
            case .insert(let i, _, _): added.insert(i)
            }
        }
        var out: [(Range<Int>, Range<Int>)] = [], i = 0, j = 0
        while i < old.count || j < new.count {
            guard gone.contains(i) || added.contains(j) else { i += 1; j += 1; continue }
            var a = i..<i, b = j..<j
            while gone.contains(a.upperBound) { a = i..<a.upperBound + 1 }
            while added.contains(b.upperBound) { b = j..<b.upperBound + 1 }
            (i, j) = (a.upperBound, b.upperBound)
            // 张小明 to 章小名 is one name, not two words with something in between.
            if let (c, d) = out.last, a.lowerBound == c.upperBound + 1, b.lowerBound == d.upperBound + 1,
               isPartOfName(old[c.upperBound]),
               [old[c], old[a], new[d], new[b]].allSatisfy({ !$0.isEmpty && $0.allSatisfy(isPartOfName) }) {
                (a, b) = (c.lowerBound..<a.upperBound, d.lowerBound..<b.upperBound)
                out.removeLast()
            }
            out.append((a, b))
        }
        return out
    }

    private static func correction(
        _ old: [Token], _ a: Range<Int>, _ new: [Token], _ b: Range<Int>, _ after: String, _ vocabulary: [String]
    ) -> Correction? {
        var a = a, b = b
        guard !a.isEmpty, !b.isEmpty, a.count <= 8, b.count <= 8,
              !old[a].contains(where: \.isPunctuation), !new[b].contains(where: \.isPunctuation),
              old[a].contains(where: { $0.text.contains(where: \.isLetter) }) else { return nil }
        if old[a].allSatisfy(\.isHan), new[b].allSatisfy(\.isHan) {
            // Which of these is right depends on the sentence, never on the word.
            if (old[a] + new[b]).allSatisfy({ dependsOnSentence.contains($0.text) }) { return nil }
            func grow(to word: Range<Int>) {
                while b.lowerBound > word.lowerBound, a.lowerBound > 0, old[a.lowerBound - 1].text == new[b.lowerBound - 1].text {
                    a = a.lowerBound - 1..<a.upperBound
                    b = b.lowerBound - 1..<b.upperBound
                }
                while b.upperBound < word.upperBound, a.upperBound < old.count, old[a.upperBound].text == new[b.upperBound].text {
                    a = a.lowerBound..<a.upperBound + 1
                    b = b.lowerBound..<b.upperBound + 1
                }
            }
            // One character says little. Take the word it is part of.
            let changed = b
            let words = NLTokenizer(unit: .word)
            words.string = after
            for word in vocabulary {
                var from = after.startIndex
                while let place = after.range(of: word, options: .caseInsensitive, range: from..<after.endIndex) {
                    let inside = new.indices.filter { place.contains(new[$0].text.startIndex) }
                    if let first = inside.first, let last = inside.last, first <= b.lowerBound, last >= b.upperBound - 1 { grow(to: first..<last + 1) }
                    from = place.upperBound
                }
            }
            if b == changed {
                grow(to: wordRange(around: b, in: new, words))
                // 有 to 又 is no name, whatever is next to it.
                if b == changed, b.count <= 2, (old[a] + new[b]).contains(where: isPartOfName) { grow(to: nameRange(around: b, in: new, words)) }
                // 林小红 rather than 小红, which is also in 小红书.
                if b.count == 2, b.lowerBound > 0, surnames.contains(new[b.lowerBound - 1].text), isWord(new[b.lowerBound - 1], words) {
                    grow(to: b.lowerBound - 1..<b.upperBound)
                }
            }
            guard a.count > 1 else { return nil }
        }
        let lesson = Correction(heard: text(old[a]), meant: text(new[b]))
        return isAnotherFact(lesson) ? nil : lesson
    }

    /// A different number, time, day or version is not a mishearing.
    private static func isAnotherFact(_ lesson: Correction) -> Bool {
        if days.contains(where: { $0.contains(lesson.heard) && $0.contains(lesson.meant) }) { return true }
        func withoutNumbers(_ s: String) -> String {
            s.replacingOccurrences(
                of: #"(?<=[周期拜])[日天末]|(?<=\p{N})\.(?=\p{N})|[\p{N}零〇一二两三四五六七八九十百千半\s]"#, with: "", options: .regularExpression)
        }
        func numbers(_ s: String) -> String { s.filter { $0.isNumber || "零〇一二两三四五六七八九十百千半日天末".contains($0) } }
        // B 二 B is B2B. But 三点 is not 3 点: that would change 第三点 as well.
        func digits(_ s: String) -> [Int?] { numbers(s).map { $0.isASCII ? $0.wholeNumberValue : Array("零一二三四五六七八九").firstIndex(of: $0) } }
        guard withoutNumbers(lesson.heard) == withoutNumbers(lesson.meant), numbers(lesson.heard) != numbers(lesson.meant) else { return false }
        return !(lesson.meant.contains(where: isLatin) && digits(lesson.heard) == digits(lesson.meant))
    }

    private static let days: [Set<String>] = [
        ["前天", "昨天", "今天", "明天", "后天"], ["早上", "上午", "中午", "下午", "晚上"],
        ["上周", "这周", "本周", "下周"], ["前年", "去年", "今年", "明年"],
    ]

    private static func text(_ tokens: ArraySlice<Token>) -> String {
        let first = tokens.first!.text, last = tokens.last!.text
        return String(first.base[first.startIndex..<last.endIndex])
    }

    private static let dependsOnSentence: Set<Substring> = ["的", "地", "得", "他", "她", "它", "那", "哪", "在", "再"]

    /// Characters that are mostly words of their own, so a name ends next to them.
    private static let ordinary = Set("""
        的地得了着过吗呢吧啊呀哦嗯呃我你您他她它们这那哪谁在再是有没不也都就还又很太更最和跟与或但把被给让叫请用从到对向往为以因所而且\
        只才刚先后上下里外来去走回进出发写看说听想要会能做作改加删点个位件条次遍几多少好吃喝买卖见等找带放拿打坐试
        """)

    /// These can be part of a name, but not when they come before or after one.
    private static let beforeNames = Set("问帮约催陪像比由将挂换选"), afterNames = Set("真群快交开号弟妹已挺总哥姐比将")
    /// The most common ones that are not everyday words as well.
    private static let surnames: Set<Substring> = ["王", "李", "张", "刘", "陈", "杨", "赵", "吴", "徐", "孙", "林", "郭"]

    private static func isPartOfName(_ token: Token) -> Bool { token.isHan && !ordinary.contains(token.text.first!) }

    private static func trimmed(_ tokens: [Token], _ range: Range<Int>) -> Range<Int> {
        var range = range
        while let first = range.first, tokens[first].isPunctuation { range = first + 1..<range.upperBound }
        while let last = range.last, tokens[last].isPunctuation { range = range.lowerBound..<last }
        return range
    }

    private static func wordRange(around range: Range<Int>, in tokens: [Token], _ words: NLTokenizer) -> Range<Int> {
        let start = words.tokenRange(at: tokens[range.lowerBound].text.startIndex).lowerBound
        let end = words.tokenRange(at: tokens[range.upperBound - 1].text.startIndex).upperBound
        let inside = tokens.indices.filter { tokens[$0].text.startIndex >= start && tokens[$0].text.endIndex <= end }
        return min(inside.first ?? range.lowerBound, range.lowerBound)..<max((inside.last ?? 0) + 1, range.upperBound)
    }

    /// The tokenizer does not know most names and takes them apart: 飞书 becomes 飞 and 书.
    private static func nameRange(around range: Range<Int>, in tokens: [Token], _ words: NLTokenizer) -> Range<Int> {
        func belongs(_ i: Int) -> Bool { tokens.indices.contains(i) && isPartOfName(tokens[i]) && isWord(tokens[i], words) }
        guard range.allSatisfy(belongs) || range.count == 1 else { return range }
        func grown(before: Set<Character>, after: Set<Character>) -> Range<Int> {
            var out = range
            while out.lowerBound > range.lowerBound - 2, belongs(out.lowerBound - 1), !before.contains(tokens[out.lowerBound - 1].text.first!) {
                out = out.lowerBound - 1..<out.upperBound
            }
            while out.upperBound < range.upperBound + 2, belongs(out.upperBound), !after.contains(tokens[out.upperBound].text.first!) {
                out = out.lowerBound..<out.upperBound + 1
            }
            return out
        }
        var name = grown(before: beforeNames, after: afterNames)
        // 李志群 is a name, 飞书群 a group in 飞书.
        if name.count == 2, name.lowerBound < range.lowerBound, surnames.contains(tokens[name.lowerBound].text),
           belongs(name.upperBound), "群真".contains(tokens[name.upperBound].text) { name = name.lowerBound..<name.upperBound + 1 }
        return name.count > 1 ? name : grown(before: [], after: [])
    }

    private static func isWord(_ token: Token, _ words: NLTokenizer) -> Bool {
        words.tokenRange(at: token.text.startIndex) == token.text.startIndex..<token.text.endIndex
    }

    // MARK: Tokens

    /// One Chinese character, one word or number in any other script, or one punctuation mark.
    /// Node.js, C++ and 3.5 are one word each.
    struct Token {
        var text: Substring
        var isHan: Bool
        var isPunctuation: Bool
        var isWord: Bool { !isHan && !isPunctuation }
    }

    static func tokens(_ text: String) -> [Token] {
        var out: [Token] = []
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i], next = text.index(after: i)
            defer { i = max(i, next) }
            if c.isWhitespace { continue }
            if isHan(c) || !(c.isLetter || c.isNumber) {
                out.append(Token(text: text[i..<next], isHan: isHan(c), isPunctuation: !isHan(c)))
            } else {
                func continues(_ i: String.Index) -> Bool {
                    i < text.endIndex && (text[i].isLetter || text[i].isNumber) && !isHan(text[i])
                }
                var end = next
                while end < text.endIndex, continues(end) || "+#".contains(text[end])
                    || (".-_'/&@".contains(text[end]) && continues(text.index(after: end))) { end = text.index(after: end) }
                out.append(Token(text: text[i..<end], isHan: false, isPunctuation: false))
                i = end
            }
        }
        return out
    }

    private static func isHan(_ c: Character) -> Bool { TextNormalizer.isHan(c) }
    private static func isLatin(_ c: Character) -> Bool { c.isLetter && c.isASCII }
}
