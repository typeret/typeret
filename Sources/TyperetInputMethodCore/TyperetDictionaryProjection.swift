import Foundation

/// Mirrors the gateway's dictionary_kana_projection, independently of the
/// interactive Tab/F-key conversion rules (notably "nn" before a vowel).
struct TyperetDictionaryProjection {
    private(set) var text: [Character] = []
    private(set) var blockedEnds: Set<Int> = []

    // Keep these constants aligned with the gateway's tables.rs.
    private static let extensions = "jsonl|yaml|toml|swift|ipynb|proto|xhtml|plist|woff2|cmake|gradle|docker|json|yml|tsx|jsx|css|scss|html|xml|sql|csv|tsv|txt|log|env|cfg|ini|conf|lock|pdf|png|jpg|jpeg|webp|svg|gif|mp4|mp3|wav|zip|tar|gz|tgz|whl|dmg|app|bin|out|py|ts|js|rs|go|md|sh|rb|kt|java|cpp|hpp|cc|hh|db|so|dylib|tsbuildinfo"
    private static let protected = try! NSRegularExpression(pattern: [
        #"https?://[^\s]+"#,
        #"\.(?:gitignore|gitmodules|gitattributes|prettierrc|eslintrc|editorconfig|npmrc|nvmrc|python-version|tool-versions|zshrc|bashrc|zprofile|env(?:\.[A-Za-z0-9_-]+)?|DS_Store)"#,
        #"[A-Za-z0-9_-]+(?:/[A-Za-z0-9_.-]+)*\.(?:\#(extensions))"#,
        #"[A-Za-z0-9_.-]+/"#,
        #"--[A-Za-z][A-Za-z0-9_-]*(?=\s|$)"#,
        #"(?<!\S)-[A-Za-z][A-Za-z0-9_-]*(?=\s|$)"#,
        #"\bv\d+(?:\.\d+){1,3}(?:-[A-Za-z0-9.]+)?"#,
        #"[A-Za-z0-9_]+:[0-9]+"#,
        #"[A-Za-z0-9]+_[A-Za-z0-9_]*(?=\s|[.,?!]|$)"#,
        #"(?<!\S)[A-Z][A-Za-z0-9-]{1,24}(?=\s)"#,
        #"[A-Z]{2,}(?:[0-9]+)?"#,
        #"\d+(?:[.,:/-]\d+)*"#
    ].joined(separator: "|"))
    private static let fileExtensions = try! NSRegularExpression(pattern: #"(?:\.(?:\#(extensions)))+$"#)
    private static let table: [String: String] = [
        "ltsu": "っ", "xtsu": "っ", "...": "…", "bya": "びゃ", "bye": "びぇ", "byi": "びぃ", "byo": "びょ",
        "byu": "びゅ", "cha": "ちゃ", "che": "ちぇ", "chi": "ち", "cho": "ちょ", "chu": "ちゅ", "cya": "ちゃ",
        "cye": "ちぇ", "cyi": "ちぃ", "cyo": "ちょ", "cyu": "ちゅ", "dha": "でゃ", "dhe": "でぇ", "dhi": "でぃ",
        "dho": "でょ", "dhu": "でゅ", "dwu": "どぅ", "dya": "ぢゃ", "dye": "ぢぇ", "dyi": "ぢぃ", "dyo": "ぢょ",
        "dyu": "でゅ", "fya": "ふゃ", "fyo": "ふょ", "fyu": "ふゅ", "gwa": "ぐぁ", "gwe": "ぐぇ", "gwi": "ぐぃ",
        "gwo": "ぐぉ", "gwu": "ぐぅ", "gya": "ぎゃ", "gye": "ぎぇ", "gyi": "ぎぃ", "gyo": "ぎょ", "gyu": "ぎゅ",
        "hya": "ひゃ", "hye": "ひぇ", "hyi": "ひぃ", "hyo": "ひょ", "hyu": "ひゅ", "jya": "じゃ", "jye": "じぇ",
        "jyi": "じぃ", "jyo": "じょ", "jyu": "じゅ", "kwa": "くぁ", "kwe": "くぇ", "kwi": "くぃ", "kwo": "くぉ",
        "kwu": "くぅ", "kya": "きゃ", "kye": "きぇ", "kyi": "きぃ", "kyo": "きょ", "kyu": "きゅ", "ltu": "っ",
        "lwa": "ゎ", "lya": "ゃ", "lyo": "ょ", "lyu": "ゅ", "mya": "みゃ", "mye": "みぇ", "myi": "みぃ",
        "myo": "みょ", "myu": "みゅ", "nya": "にゃ", "nye": "にぇ", "nyi": "にぃ", "nyo": "にょ", "nyu": "にゅ",
        "pya": "ぴゃ", "pye": "ぴぇ", "pyi": "ぴぃ", "pyo": "ぴょ", "pyu": "ぴゅ", "rya": "りゃ", "rye": "りぇ",
        "ryi": "りぃ", "ryo": "りょ", "ryu": "りゅ", "sha": "しゃ", "she": "しぇ", "shi": "し", "sho": "しょ",
        "shu": "しゅ", "swi": "すぃ", "sya": "しゃ", "sye": "しぇ", "syi": "しぃ", "syo": "しょ", "syu": "しゅ",
        "tha": "てゃ", "the": "てぇ", "thi": "てぃ", "tho": "てょ", "thu": "てゅ", "tsa": "つぁ", "tse": "つぇ",
        "tsi": "つぃ", "tso": "つぉ", "tsu": "つ", "twu": "とぅ", "tya": "ちゃ", "tye": "ちぇ", "tyi": "ちぃ",
        "tyo": "ちょ", "tyu": "ちゅ", "vya": "ゔゃ", "vyo": "ゔょ", "vyu": "ゔゅ", "wha": "うぁ", "whe": "うぇ",
        "whi": "うぃ", "who": "うぉ", "xtu": "っ", "xwa": "ゎ", "xya": "ゃ", "xyo": "ょ", "xyu": "ゅ",
        "zwi": "ずぃ", "zya": "じゃ", "zye": "じぇ", "zyi": "じぃ", "zyo": "じょ", "zyu": "じゅ", "ba": "ば",
        "be": "べ", "bi": "び", "bo": "ぼ", "bu": "ぶ", "da": "だ", "de": "で", "di": "ぢ",
        "do": "ど", "du": "づ", "fa": "ふぁ", "fe": "ふぇ", "fi": "ふぃ", "fo": "ふぉ", "fu": "ふ",
        "ga": "が", "ge": "げ", "gi": "ぎ", "go": "ご", "gu": "ぐ", "ha": "は", "he": "へ",
        "hi": "ひ", "ho": "ほ", "hu": "ふ", "ja": "じゃ", "je": "じぇ", "ji": "じ", "jo": "じょ",
        "ju": "じゅ", "ka": "か", "ke": "け", "ki": "き", "ko": "こ", "ku": "く", "la": "ぁ",
        "le": "ぇ", "li": "ぃ", "lo": "ぉ", "lu": "ぅ", "ma": "ま", "me": "め", "mi": "み",
        "mo": "も", "mu": "む", "n'": "ん", "na": "な", "ne": "ね", "ni": "に", "nn": "ん",
        "no": "の", "nu": "ぬ", "pa": "ぱ", "pe": "ぺ", "pi": "ぴ", "po": "ぽ", "pu": "ぷ",
        "qa": "くぁ", "qe": "くぇ", "qi": "くぃ", "qo": "くぉ", "qu": "くぅ", "ra": "ら", "re": "れ",
        "ri": "り", "ro": "ろ", "ru": "る", "sa": "さ", "se": "せ", "si": "し", "so": "そ",
        "su": "す", "ta": "た", "te": "て", "ti": "ち", "to": "と", "tu": "つ", "va": "ゔぁ",
        "ve": "ゔぇ", "vi": "ゔぃ", "vo": "ゔぉ", "vu": "ゔ", "wa": "わ", "we": "うぇ", "wi": "うぃ",
        "wo": "を", "xa": "ぁ", "xe": "ぇ", "xi": "ぃ", "xo": "ぉ", "xu": "ぅ", "ya": "や",
        "yo": "よ", "yu": "ゆ", "za": "ざ", "ze": "ぜ", "zi": "じ", "zo": "ぞ", "zu": "ず",
        "!": "！", ",": "、", "-": "ー", ".": "。", "?": "？", "[": "「", "]": "」",
        "a": "あ", "e": "え", "i": "い", "o": "お", "u": "う", "~": "〜",
    ]

    init(_ input: String) {
        var start = input.startIndex
        for match in Self.protected.matches(in: input, range: NSRange(input.startIndex..., in: input)) {
            guard let range = Range(match.range, in: input) else { continue }
            append(Self.convert(input[start..<range.lowerBound]))
            append(Self.protectedSegment(input[range]))
            start = range.upperBound
        }
        append(Self.convert(input[start...]))
    }

    private mutating func append(_ segment: String) {
        // Residual ASCII letters invalidate the preceding kana in this segment.
        for (i, ch) in segment.enumerated() {
            if i > 0 && ch.isASCII && ch.isLetter { blockedEnds.insert(text.count) }
            text.append(ch)
        }
    }

    private static func convert(_ input: Substring) -> String {
        var rest = input
        var output = ""
        while let ch = rest.first {
            let next = rest.dropFirst()
            if ch == "t" && next.hasPrefix("ch") ||
                ("bcdfghjklmpqrstvwxz".contains(ch) && ch == next.first &&
                 (table[String(next.prefix(2))] != nil || table[String(next.prefix(3))] != nil)) {
                output.append("っ")
                rest = next
                continue
            }
            var length = rest.prefix(4).count
            while length > 1 && table[String(rest.prefix(length))] == nil { length -= 1 }
            let key = String(rest.prefix(length))
            if let mapped = table[key] {
                output += mapped
            } else if ch == "n" && !(next.first.map { "aeinouy".contains($0) } ?? false) {
                output.append("ん")
            } else {
                output.append(ch)
            }
            rest = rest.dropFirst(length)
        }
        return output
    }

    private static let particles = [
        "kara", "made", "yori", "ya", "wo", "no", "ni", "de", "to", "ha", "ga", "he", "te", "ba", "wa"
    ]

    private static func hasKanaTail(_ tail: Substring, url: Bool) -> Bool {
        for particle in particles where tail.hasPrefix(particle) {
            let rest = tail.dropFirst(particle.count)
            if url && rest.count < 3 { continue }
            let converted = convert(rest)
            if converted.count >= 2 && !converted.contains(where: \.isASCII)
                && !convert(tail).contains(where: \.isASCII) { return true }
        }
        return false
    }

    private static func protectedSegment(_ token: Substring) -> String {
        // Restore Japanese text swallowed by a URL, identifier or filename match.
        if token.hasPrefix("http://") || token.hasPrefix("https://") {
            let schemeLength = token.hasPrefix("https://") ? 8 : 7
            let hostStart = token.index(token.startIndex, offsetBy: schemeLength)
            for i in token.suffixWhileLowercase.indices where i > hostStart {
                if hasKanaTail(token[i...], url: true) {
                    return String(token[..<i]) + convert(token[i...])
                }
            }
            return String(token)
        }
        guard token.count >= 12 else { return String(token) }
        if token.count <= 16, token.first?.isUppercase == true, token.dropFirst().allSatisfy(\.isLowercase) {
            return String(token)
        }
        let converted = convert(token)
        var run = 0
        for ch in converted {
            let isHiragana = ("か"..."も").contains(ch) || "あいうえおやゆよらりるれろわをんゃゅょ".contains(ch)
            run = isHiragana ? run + 1 : 0
            if run >= 7 { return converted }
        }
        if let underscore = token.lastIndex(of: "_") {
            let tail = token[token.index(after: underscore)...]
            if tail.allSatisfy(\.isLowercase),
               particles.contains(where: { tail.hasSuffix($0) && tail.count >= $0.count + 3 }) {
                return converted
            }
            for i in tail.suffixWhileLowercase.indices where hasKanaTail(tail[i...], url: false) {
                return converted
            }
        }
        if token.contains(".") {
            let name = String(token)
            if let match = fileExtensions.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
               let range = Range(match.range, in: name) {
                let stem = name[..<range.lowerBound]
                if stem.count >= 3 && stem.allSatisfy(\.isLowercase) {
                    for n in 1...min(4, stem.count - 2) {
                        let head = stem.prefix(n)
                        if (head.hasPrefix("x") || head.hasPrefix("l") || ["ya", "wo", "no", "ni", "de", "to"].contains(String(head)))
                            && !convert(head).contains(where: \.isASCII) { return converted }
                    }
                }
            }
        }
        return String(token)
    }
}

private extension Substring {
    var suffixWhileLowercase: Substring {
        guard let last = lastIndex(where: { !$0.isASCII || !$0.isLowercase }) else { return self }
        return self[index(after: last)...]
    }
}
