import Foundation

/// Stateless romaji -> hiragana / katakana / half-width katakana and ASCII ->
/// full-width conversion used by the local Tab candidate and F6-F9 direct
/// conversion paths.  It deliberately treats the complete raw buffer as one
/// unit and never throws on mixed ASCII, digits, symbols, or non-ASCII text.
public enum TyperetRomajiKana {
    private static let romajiTable: [String: String] = [
        // Vowels
        "a": "あ", "i": "い", "u": "う", "e": "え", "o": "お",
        // K
        "ka": "か", "ki": "き", "ku": "く", "ke": "け", "ko": "こ",
        "kya": "きゃ", "kyu": "きゅ", "kyo": "きょ",
        // G
        "ga": "が", "gi": "ぎ", "gu": "ぐ", "ge": "げ", "go": "ご",
        "gya": "ぎゃ", "gyu": "ぎゅ", "gyo": "ぎょ",
        // S
        "sa": "さ", "si": "し", "shi": "し", "su": "す", "se": "せ", "so": "そ",
        "sya": "しゃ", "sha": "しゃ", "syu": "しゅ", "shu": "しゅ",
        "syo": "しょ", "sho": "しょ", "sye": "しぇ", "she": "しぇ",
        // Z / J
        "za": "ざ", "zi": "じ", "ji": "じ", "zu": "ず", "ze": "ぜ", "zo": "ぞ",
        "zya": "じゃ", "ja": "じゃ", "jya": "じゃ",
        "zyu": "じゅ", "ju": "じゅ", "jyu": "じゅ",
        "zyo": "じょ", "jo": "じょ", "jyo": "じょ", "zye": "じぇ", "je": "じぇ", "jye": "じぇ",
        // T / CH / TS
        "ta": "た", "ti": "ち", "chi": "ち", "tu": "つ", "tsu": "つ", "te": "て", "to": "と",
        "tya": "ちゃ", "cha": "ちゃ", "cya": "ちゃ",
        "tyu": "ちゅ", "chu": "ちゅ", "cyu": "ちゅ",
        "tyo": "ちょ", "cho": "ちょ", "cyo": "ちょ",
        "tye": "ちぇ", "che": "ちぇ", "cye": "ちぇ",
        "tha": "てゃ", "thi": "てぃ", "thu": "てゅ", "the": "てぇ", "tho": "てょ",
        "twa": "とぁ", "twi": "とぃ", "twu": "とぅ", "twe": "とぇ", "two": "とぉ",
        // D
        "da": "だ", "di": "ぢ", "du": "づ", "de": "で", "do": "ど",
        "dya": "ぢゃ", "dyu": "ぢゅ", "dyo": "ぢょ",
        "dha": "でゃ", "dhi": "でぃ", "dhu": "でゅ", "dhe": "でぇ", "dho": "でょ",
        "dwa": "どぁ", "dwi": "どぃ", "dwu": "どぅ", "dwe": "どぇ", "dwo": "どぉ",
        // N
        "na": "な", "ni": "に", "nu": "ぬ", "ne": "ね", "no": "の",
        "nya": "にゃ", "nyu": "にゅ", "nyo": "にょ",
        // H / F
        "ha": "は", "hi": "ひ", "hu": "ふ", "fu": "ふ", "he": "へ", "ho": "ほ",
        "hya": "ひゃ", "hyu": "ひゅ", "hyo": "ひょ",
        "fa": "ふぁ", "fi": "ふぃ", "fe": "ふぇ", "fo": "ふぉ",
        "fya": "ふゃ", "fyu": "ふゅ", "fyo": "ふょ",
        // B
        "ba": "ば", "bi": "び", "bu": "ぶ", "be": "べ", "bo": "ぼ",
        "bya": "びゃ", "byu": "びゅ", "byo": "びょ",
        // P
        "pa": "ぱ", "pi": "ぴ", "pu": "ぷ", "pe": "ぺ", "po": "ぽ",
        "pya": "ぴゃ", "pyu": "ぴゅ", "pyo": "ぴょ",
        // M
        "ma": "ま", "mi": "み", "mu": "む", "me": "め", "mo": "も",
        "mya": "みゃ", "myu": "みゅ", "myo": "みょ",
        // Y
        "ya": "や", "yu": "ゆ", "yo": "よ", "ye": "いぇ",
        // R
        "ra": "ら", "ri": "り", "ru": "る", "re": "れ", "ro": "ろ",
        "rya": "りゃ", "ryu": "りゅ", "ryo": "りょ",
        // W
        "wa": "わ", "wi": "うぃ", "we": "うぇ", "wo": "を",
        "wha": "うぁ", "whi": "うぃ", "whe": "うぇ", "who": "うぉ",
        // V
        "va": "ゔぁ", "vi": "ゔぃ", "vu": "ゔ", "ve": "ゔぇ", "vo": "ゔぉ",
        "vya": "ゔゃ", "vyu": "ゔゅ", "vyo": "ゔょ",
        // C (legacy IME compatibility)
        "ca": "か", "ci": "し", "cu": "く", "ce": "せ", "co": "こ",
        // X / L small kana and sokuon
        "xa": "ぁ", "xi": "ぃ", "xu": "ぅ", "xe": "ぇ", "xo": "ぉ",
        "la": "ぁ", "li": "ぃ", "lu": "ぅ", "le": "ぇ", "lo": "ぉ",
        "xya": "ゃ", "xyu": "ゅ", "xyo": "ょ",
        "lya": "ゃ", "lyu": "ゅ", "lyo": "ょ",
        "xwa": "ゎ", "lwa": "ゎ",
        "xtsu": "っ", "ltsu": "っ", "xtu": "っ", "ltu": "っ",
        "tsa": "つぁ", "tsi": "つぃ", "tse": "つぇ", "tso": "つぉ"
    ]

    private static let maxRomajiKeyLength = 4

    public static func romajiToHiragana(_ input: String) -> String {
        let characters = Array(input)
        var output = String()
        output.reserveCapacity(characters.count)

        func normalized(_ character: Character) -> Character {
            guard let scalar = character.unicodeScalars.first,
                  character.unicodeScalars.count == 1,
                  scalar.value >= 0x41, scalar.value <= 0x5A,
                  let lowered = Unicode.Scalar(scalar.value + 0x20)
            else {
                return character
            }
            return Character(lowered)
        }

        func isASCIILetter(_ character: Character) -> Bool {
            guard let scalar = character.unicodeScalars.first,
                  character.unicodeScalars.count == 1
            else {
                return false
            }
            return (scalar.value >= 0x61 && scalar.value <= 0x7A)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
        }

        func isVowel(_ character: Character) -> Bool {
            character == "a" || character == "i" || character == "u"
                || character == "e" || character == "o"
        }

        func isConsonant(_ character: Character) -> Bool {
            isASCIILetter(character) && !isVowel(character)
        }

        func matchRomaji(_ start: Int, _ characters: [Character]) -> (String, Int)? {
            let maxLength = min(maxRomajiKeyLength, characters.count - start)
            guard maxLength > 0 else {
                return nil
            }
            var length = maxLength
            while length >= 1 {
                var key = String()
                key.reserveCapacity(length)
                for offset in 0..<length {
                    key.append(normalized(characters[start + offset]))
                }
                if let kana = romajiTable[key] {
                    return (kana, length)
                }
                length -= 1
            }
            return nil
        }

        var index = 0
        while index < characters.count {
            let original = characters[index]
            let character = normalized(original)

            if character == "-" {
                output.append("ー")
                index += 1
                continue
            }
            guard isASCIILetter(character) else {
                output.append(original)
                index += 1
                continue
            }

            // Moraic nasal handling: nn/子音前のn/末尾のn -> ん, but n before a
            // vowel or y still starts a normal na/ni/nya syllable.
            if character == "n" {
                if index + 1 < characters.count {
                    let next = normalized(characters[index + 1])
                    if next == "'" {
                        output.append("ん")
                        index += 2
                        continue
                    }
                    if next == "n" {
                        let third = index + 2 < characters.count
                            ? normalized(characters[index + 2])
                            : nil
                        if let third, isVowel(third) || third == "y" {
                            output.append("ん")
                            index += 1
                            continue
                        }
                        output.append("ん")
                        index += 2
                        continue
                    }
                    if isVowel(next) || next == "y" {
                        if let (kana, length) = matchRomaji(index, characters) {
                            output += kana
                            index += length
                            continue
                        }
                        output.append("ん")
                        index += 1
                        continue
                    }
                    output.append("ん")
                    index += 1
                    continue
                }
                output.append("ん")
                index += 1
                continue
            }

            // Sokuon: doubled consonant -> small っ, then process the second
            // consonant with the following vowel (kk -> っ + か, tta -> った).
            // t + ch also forms a sokuon (matcha -> まっちゃ).
            if index + 1 < characters.count {
                let next = normalized(characters[index + 1])
                if character == "t",
                   next == "c",
                   index + 2 < characters.count,
                   normalized(characters[index + 2]) == "h" {
                    output.append("っ")
                    index += 1
                    continue
                }
                if next == character,
                   isConsonant(character),
                   character != "l",
                   character != "x" {
                    output.append("っ")
                    index += 1
                    continue
                }
            }

            if let (kana, length) = matchRomaji(index, characters) {
                output += kana
                index += length
                continue
            }

            output.append(original)
            index += 1
        }
        return output
    }

    private static let halfwidthKatakanaTable: [Unicode.Scalar: String] = [
        // Vowels & small vowels
        "ア": "ｱ", "イ": "ｲ", "ウ": "ｳ", "エ": "ｴ", "オ": "ｵ",
        "ァ": "ｧ", "ィ": "ｨ", "ゥ": "ｩ", "ェ": "ｪ", "ォ": "ｫ",
        // K / G
        "カ": "ｶ", "キ": "ｷ", "ク": "ｸ", "ケ": "ｹ", "コ": "ｺ",
        "ガ": "ｶﾞ", "ギ": "ｷﾞ", "グ": "ｸﾞ", "ゲ": "ｹﾞ", "ゴ": "ｺﾞ",
        // S / Z
        "サ": "ｻ", "シ": "ｼ", "ス": "ｽ", "セ": "ｾ", "ソ": "ｿ",
        "ザ": "ｻﾞ", "ジ": "ｼﾞ", "ズ": "ｽﾞ", "ゼ": "ｾﾞ", "ゾ": "ｿﾞ",
        // T / D / sokuon
        "タ": "ﾀ", "チ": "ﾁ", "ツ": "ﾂ", "テ": "ﾃ", "ト": "ﾄ",
        "ダ": "ﾀﾞ", "ヂ": "ﾁﾞ", "ヅ": "ﾂﾞ", "デ": "ﾃﾞ", "ド": "ﾄﾞ",
        "ッ": "ｯ",
        // N
        "ナ": "ﾅ", "ニ": "ﾆ", "ヌ": "ﾇ", "ネ": "ﾈ", "ノ": "ﾉ",
        // H / B / P
        "ハ": "ﾊ", "ヒ": "ﾋ", "フ": "ﾌ", "ヘ": "ﾍ", "ホ": "ﾎ",
        "バ": "ﾊﾞ", "ビ": "ﾋﾞ", "ブ": "ﾌﾞ", "ベ": "ﾍﾞ", "ボ": "ﾎﾞ",
        "パ": "ﾊﾟ", "ピ": "ﾋﾟ", "プ": "ﾌﾟ", "ペ": "ﾍﾟ", "ポ": "ﾎﾟ",
        // M
        "マ": "ﾏ", "ミ": "ﾐ", "ム": "ﾑ", "メ": "ﾒ", "モ": "ﾓ",
        // Y & small y
        "ヤ": "ﾔ", "ユ": "ﾕ", "ヨ": "ﾖ",
        "ャ": "ｬ", "ュ": "ｭ", "ョ": "ｮ",
        // R
        "ラ": "ﾗ", "リ": "ﾘ", "ル": "ﾙ", "レ": "ﾚ", "ロ": "ﾛ",
        // W / N / V / archaic & small fallbacks
        "ワ": "ﾜ", "ヲ": "ｦ", "ン": "ﾝ",
        "ヴ": "ｳﾞ",
        "ヮ": "ﾜ", "ヰ": "ｲ", "ヱ": "ｴ", "ヵ": "ｶ", "ヶ": "ｹ",
        // Prolonged sound mark & Japanese punctuation
        "ー": "ｰ", "。": "｡", "「": "｢", "」": "｣", "、": "､", "・": "･",
        "゛": "ﾞ", "゜": "ﾟ", "\u{3000}": " "
    ]

    public static func hiraganaToKatakana(_ input: String) -> String {
        var output = String()
        output.reserveCapacity(input.count)
        for scalar in input.unicodeScalars {
            let value = scalar.value
            if value >= 0x3041, value <= 0x3096, let converted = Unicode.Scalar(value + 0x60) {
                output.unicodeScalars.append(converted)
            } else {
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    public static func romajiToKatakana(_ input: String) -> String {
        hiraganaToKatakana(romajiToHiragana(input))
    }

    public static func katakanaToHalfwidthKatakana(_ input: String) -> String {
        var output = String()
        output.reserveCapacity(input.count)
        for scalar in input.unicodeScalars {
            if let mapped = halfwidthKatakanaTable[scalar] {
                output += mapped
            } else {
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    public static func romajiToHalfwidthKatakana(_ input: String) -> String {
        katakanaToHalfwidthKatakana(romajiToKatakana(input))
    }

    public static func asciiToFullwidth(_ input: String) -> String {
        var output = String()
        output.reserveCapacity(input.count)
        for scalar in input.unicodeScalars {
            let value = scalar.value
            if value == 0x20 {
                output.append("\u{3000}")
            } else if value >= 0x21, value <= 0x7E, let converted = Unicode.Scalar(value + 0xFEE0) {
                output.unicodeScalars.append(converted)
            } else {
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    public static func fullwidthASCIIVariants(_ input: String) -> [String] {
        guard !input.isEmpty else {
            return []
        }
        var variants: [String] = []
        var seen = Set<String>()
        func append(_ raw: String) {
            let converted = asciiToFullwidth(raw)
            if !converted.isEmpty, seen.insert(converted).inserted {
                variants.append(converted)
            }
        }
        append(input)
        append(input.uppercased())
        append(input.lowercased())
        append(capitalizedASCII(input))
        return variants
    }

    private static func capitalizedASCII(_ input: String) -> String {
        var output = String()
        output.reserveCapacity(input.count)
        var atWordStart = true
        for scalar in input.unicodeScalars {
            let value = scalar.value
            let isUpper = value >= 0x41 && value <= 0x5A
            let isLower = value >= 0x61 && value <= 0x7A
            if isUpper || isLower {
                if atWordStart {
                    if isLower, let upper = Unicode.Scalar(value - 0x20) {
                        output.unicodeScalars.append(upper)
                    } else {
                        output.unicodeScalars.append(scalar)
                    }
                    atWordStart = false
                } else {
                    if isUpper, let lower = Unicode.Scalar(value + 0x20) {
                        output.unicodeScalars.append(lower)
                    } else {
                        output.unicodeScalars.append(scalar)
                    }
                }
            } else {
                output.unicodeScalars.append(scalar)
                atWordStart = true
            }
        }
        return output
    }
}
