import Foundation

/// Transcripts cut into pieces that can be compared: one per Chinese character, per Latin word
/// and per number. Numbers are compared by value, so 一万五千, 15000 and 1.5 万 are the same.
struct SpokenToken: Equatable {
    var text: String
    /// Where it stands, in characters.
    var place: Range<Int>
    /// Punctuation follows.
    var ends = false
    var isNumber: Bool { text.hasPrefix("#") }
    var isLatin: Bool { !isNumber && text.first?.isASCII == true }

    static func scan(_ text: String) -> [SpokenToken] {
        var out: [SpokenToken] = []
        var word = "", number = "", start = 0, isPercent = false
        let chars = Array(text)
        func flush(_ end: Int) {
            if !word.isEmpty { out.append(.init(text: word.lowercased(), place: start..<end)); word = "" }
            if let (a, b) = SpokenNumber.range(number) {
                out += [.init(text: "#\(a)", place: start..<(end - 1)), .init(text: "#\(b)", place: (end - 1)..<end)]
            } else if !number.isEmpty {
                out.append(.init(text: "#" + (SpokenNumber.value(number) ?? number) + (isPercent ? "%" : ""), place: start..<end))
            }
            (number, isPercent) = ("", false)
        }
        var end = 0, skip = 0
        for (i, ch) in chars.enumerated() {
            if skip > 0 { skip -= 1; continue }
            // 百分之三十 and 30%
            if ch == "百", chars[i...].starts(with: "百分之"), i + 3 < chars.count, "百".contains(chars[i + 3]) || SpokenNumber.isDigit(chars[i + 3]) {
                flush(end)
                start = i
                isPercent = true
                number = chars[i + 3] == "百" ? "100" : ""
                skip = number.isEmpty ? 2 : 3
                end = i + 1 + skip
                continue
            }
            if "%％".contains(ch), !number.isEmpty { isPercent = true; end = i + 1; flush(end); continue }
            // 周二三点 is Tuesday at three.
            if number.count == 1, !isPercent, SpokenNumber.isDigit(ch), let day = out.last, day.place.upperBound == start, ["周", "期", "拜"].contains(day.text) { flush(end) }
            if ch == "两", let last = number.last, !"万亿千百零".contains(last) {
                flush(end)
                // 三点两个人 goes on with a number, 六两 with a weight.
                if last != "点" { out.append(.init(text: "两", place: i..<(i + 1))); continue }
            }
            let next = i + 1 < chars.count ? chars[i + 1] : nil
            let isDigit = ch.isASCII && ch.isNumber
            // 三点二十五分, 三点一刻, 八点钟
            if let dot = number.lastIndex(of: "点") {
                let minutes = number[number.index(after: dot)...]
                if ch == "刻", ["一", "1", "三", "3"].contains(minutes) { number = number[...dot] + ("一1".contains(minutes) ? "15" : "45"); end = i + 1; flush(end); continue }
                if ch == "分" && !minutes.isEmpty && next != "钟" || ch == "钟" && minutes.isEmpty { end = i + 1; flush(end); continue }
                if ch == " ", minutes.isEmpty, chars[(i + 1)...].prefix(2).filter({ $0.isASCII && $0.isNumber }).count == 2 { continue }
                if ch == " ", !minutes.isEmpty, next == "分" { continue }
            }
            // 点, 半 and 万 only belong to a number they follow: 重点, 一半, 万一.
            if isDigit || SpokenNumber.starters.contains(ch) || !number.isEmpty && SpokenNumber.followers.contains(ch) {
                if !word.isEmpty { flush(end) }
                if number.isEmpty, !isPercent { start = i }
                number.append(ch)
            } else if !number.isEmpty, ".:：".contains(ch), next?.isNumber == true {
                number.append(ch)  // 1.5 and 3:30 are one number
            } else if !number.isEmpty, ch == ",", chars[(i + 1)...].prefix(4).prefix(while: { $0.isASCII && $0.isNumber }).count == 3 {
                continue  // 15,000
            } else if ch == " ", !number.isEmpty, let next, SpokenNumber.followers.contains(next) {
                continue  // 8 万
            } else if ch.isASCII, ch.isLetter {
                if !number.isEmpty { flush(end) }
                if word.isEmpty { start = i }
                word.append(ch)
            } else if ch == "'" || ch == "’" {
                continue
            } else {
                flush(end)
                if ch.isLetter {
                    out.append(.init(text: ch.lowercased(), place: i..<(i + 1)))
                } else if "，。！？；：、,!?;:\n".contains(ch) || ch == "." && (next == nil || next == " "), !out.isEmpty {
                    out[out.count - 1].ends = true
                }
                continue
            }
            end = i + 1
        }
        flush(end)
        return SpokenNumber.joinEnglish(out)
    }
}

enum SpokenNumber {
    private static let digits: [Character: Int] = [
        "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]
    private static let units: [Character: Double] = ["十": 10, "百": 100, "千": 1000, "万": 1e4, "亿": 1e8]
    static func isDigit(_ ch: Character) -> Bool { ch.isASCII && ch.isNumber || starters.contains(ch) }
    static let starters = Set(digits.keys).union(["十"])
    static let followers = Set("百千万亿点半")
    /// 三四个 is three or four, not 34.
    static func range(_ text: String) -> (Int, Int)? {
        let text = text.hasSuffix("点") ? text.dropLast() : text[...]  // 三四点
        guard text.count == 2, let a = digits[text.first!], let b = digits[text.last!], a > 0, b == a + 1 || a == 3 && b == 5 else { return nil }
        return (a, b)
    }

    /// The value in digits, with ":" for a decimal point and between hours and minutes, which sound
    /// the same in Chinese. Nil when it is not that simple.
    static func value(_ text: String) -> String? {
        // 1.5 万, 一点五亿
        if let last = text.last, "万亿".contains(last), let unit = units[last], let point = text.firstIndex(where: { "点.".contains($0) }) {
            guard let whole = amount(text[..<point]), let rest = fraction(text[text.index(after: point)...].dropLast()),
                  let n = Double("\(whole).\(rest)"), n < 1e6 else { return nil }
            return String(Int((n * unit).rounded()))
        }
        let parts = text.split { "点.:：".contains($0) }
        guard let first = parts.first.flatMap(amount) else { return nil }
        let rest = parts.dropFirst().map(fraction)
        if rest == ["00"] { return first }  // 3:00
        return rest.contains(nil) ? nil : ([first] + rest.compactMap { $0 }).joined(separator: ":")
    }

    private static let words: [String: Double] = Dictionary(uniqueKeysWithValues:
        ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen",
         "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"].enumerated().map { ($1, Double($0)) }
        + ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"].enumerated().map { ($1, Double($0 * 10 + 20)) })
    private static let scales: [String: Double] = ["hundred": 100, "thousand": 1000, "million": 1e6, "billion": 1e9]

    /// Twelve thousand five hundred, one point five, nine thirty.
    static func joinEnglish(_ tokens: [SpokenToken]) -> [SpokenToken] {
        var out: [SpokenToken] = []
        var i = 0
        while i < tokens.count {
            let startsHere = words[tokens[i].text] != nil || scales[tokens[i].text] != nil
                || decimal(tokens[i]) != nil && !tokens[i].ends && i + 1 < tokens.count && scales[tokens[i + 1].text] != nil
            guard startsHere else { out.append(tokens[i]); i += 1; continue }
            let first = tokens[i].place.lowerBound
            var parts: [String] = [], total = 0.0, current = 0.0, isOpen = false, afterPoint = false, last = i
            func close() { if isOpen { parts.append(String(Int(min(total + current, 1e15).rounded()))) }; (total, current, isOpen) = (0, 0, false) }
            while i < tokens.count {
                let text = tokens[i].text
                if let n = words[text] {
                    if afterPoint {
                        parts[parts.count - 1] += String(Int(n))
                    } else {
                        // Forty two is one number, nine thirty is two.
                        let fits = !isOpen || current == 0 || n < 10 && current.truncatingRemainder(dividingBy: 100) >= 20 && current.truncatingRemainder(dividingBy: 10) == 0
                            || current.truncatingRemainder(dividingBy: 100) == 0
                        if !fits { close() }
                        current += n
                        isOpen = true
                    }
                } else if let scale = scales[text], !afterPoint || parts.count == 2 {
                    if afterPoint {  // two point five million
                        current = Double(parts.joined(separator: ".")) ?? 0
                        (parts, afterPoint) = ([], false)
                    }
                    if scale == 100 { current = max(current, 1) * 100 } else { total += max(current, 1) * scale; current = 0 }
                    isOpen = true
                } else if !isOpen, parts.isEmpty, let n = decimal(tokens[i]) {
                    current = n
                    isOpen = true
                } else if text == "point", isOpen, i + 1 < tokens.count, words[tokens[i + 1].text] != nil {
                    close()
                    parts.append("")
                    afterPoint = true
                } else if text == "oh", isOpen, i + 1 < tokens.count, words[tokens[i + 1].text] != nil {
                    close()
                    parts[parts.count - 1] += "0"  // room one oh four
                    afterPoint = true
                } else if text == "and", isOpen, i > 0, scales[tokens[i - 1].text] != nil, i + 1 < tokens.count, words[tokens[i + 1].text] != nil,
                          i + 2 >= tokens.count || tokens[i + 1].ends || scales[tokens[i + 2].text] == nil {
                } else { break }
                last = i
                i += 1
                if tokens[last].ends { break }
            }
            close()
            // Four four seven one, twenty twenty six.
            let isCode = parts.count > 2 && parts.allSatisfy { $0.count == 1 }
            let isYear = parts.count == 2 && ["17", "18", "19", "20"].contains(parts[0]) && parts[1].count == 2 && !afterPoint
            out.append(.init(text: "#" + parts.joined(separator: isCode || isYear ? "" : ":"), place: first..<tokens[last].place.upperBound, ends: tokens[last].ends))
        }
        for i in out.indices.dropFirst().reversed() where out[i].text == "percent" && out[i - 1].isNumber && !out[i - 1].ends && !out[i - 1].text.hasSuffix("%") {
            out[i - 1] = .init(text: out[i - 1].text + "%", place: out[i - 1].place.lowerBound..<out[i].place.upperBound, ends: out[i].ends)
            out.remove(at: i)
        }
        return out
    }

    /// 25 or 2.5, as in 2.5 million.
    private static func decimal(_ token: SpokenToken) -> Double? {
        guard token.isNumber, let n = Double(token.text.dropFirst().replacing(":", with: ".")), n < 1e9 else { return nil }
        return n
    }

    private static func plain(_ text: Substring) -> String? {
        var out = ""
        for ch in text {
            if ch.isASCII, ch.isNumber { out.append(ch) } else if let d = digits[ch] { out += String(d) } else { return nil }
        }
        return out.isEmpty ? nil : out
    }

    /// What follows 点: 三点五, 三点零五, 三点十五, 三点半.
    private static func fraction(_ text: Substring) -> String? { text == "半" ? "30" : plain(text) ?? amount(text) }

    private static func amount(_ text: Substring) -> String? {
        if let same = plain(text) {
            // 零四二三 is a code.
            if same.count > 2 { return same }
            let short = same.drop { $0 == "0" }
            return short.isEmpty ? "0" : String(short)
        }
        var total = 0.0, section = 0.0, current: Double?, lastUnit = 1.0, sawZero = false, wasASCII = false
        for ch in text {
            if ch.isASCII, let d = ch.wholeNumberValue {
                guard current == nil || wasASCII else { return nil }
                current = (current ?? 0) * 10 + Double(d)
                wasASCII = true
                continue
            }
            defer { wasASCII = false }
            if let d = digits[ch] {
                guard current == nil else { return nil }
                if d == 0 { sawZero = true } else { current = Double(d) }
            } else if let unit = units[ch] {
                if unit < 1e4 {
                    section += (current ?? 1) * unit
                } else {
                    guard current != nil || section > 0 || total > 0 else { return nil }
                    section += current ?? 0
                    if unit == 1e8 { total = (total + section) * unit } else { total += section * unit }
                    section = 0
                }
                (current, lastUnit, sawZero) = (nil, unit, false)
            } else { return nil }
        }
        // 三万五 is 35000 and 两百五 is 250, but 两百零五 is 205.
        if let current { section += lastUnit > 10 && !sawZero && current < 10 ? current * lastUnit / 10 : current }
        total += section
        return total < 1e15 ? String(Int(total)) : nil
    }
}
