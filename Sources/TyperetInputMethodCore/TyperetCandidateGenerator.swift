import Foundation

public struct TyperetCandidateGenerationOptions: Equatable, Sendable {
    public var initialStaticCandidateCount: Int
    public var maxStaticCandidates: Int
    public var maxFallbackCandidates: Int
    public var maxFallbackCandidatesPerPrefix: Int

    public init(
        initialStaticCandidateCount: Int = 3,
        maxStaticCandidates: Int = 255,
        maxFallbackCandidates: Int = 12,
        maxFallbackCandidatesPerPrefix: Int = 8
    ) {
        self.initialStaticCandidateCount = max(0, initialStaticCandidateCount)
        self.maxStaticCandidates = max(1, maxStaticCandidates)
        self.maxFallbackCandidates = max(0, maxFallbackCandidates)
        self.maxFallbackCandidatesPerPrefix = max(1, maxFallbackCandidatesPerPrefix)
    }
}

/// Builds the local Tab candidate list entirely in Swift:
/// user dictionary -> top 3 static dictionary candidates -> hiragana ->
/// full-width katakana -> remaining static candidates -> half-width katakana ->
/// full-width alphanumeric -> raw ASCII.  All results are deduplicated in
/// first-seen order with empty strings removed.
public struct TyperetCandidateGenerator: Sendable {
    public var staticDictionary: TyperetStaticDictionary?
    public var options: TyperetCandidateGenerationOptions

    public init(
        staticDictionary: TyperetStaticDictionary?,
        options: TyperetCandidateGenerationOptions = TyperetCandidateGenerationOptions()
    ) {
        self.staticDictionary = staticDictionary
        self.options = options
    }

    public static func generate(
        rawBuffer: String,
        userDictionaryEntries: [TyperetUserDictionaryEntry],
        staticDictionary: TyperetStaticDictionary?,
        options: TyperetCandidateGenerationOptions = TyperetCandidateGenerationOptions()
    ) -> [String] {
        TyperetCandidateGenerator(staticDictionary: staticDictionary, options: options)
            .generate(rawBuffer: rawBuffer, userDictionaryEntries: userDictionaryEntries)
    }

    public func generate(
        rawBuffer: String,
        userDictionaryEntries: [TyperetUserDictionaryEntry]
    ) -> [String] {
        let hiragana = TyperetRomajiKana.romajiToHiragana(rawBuffer)
        let katakana = TyperetRomajiKana.hiraganaToKatakana(hiragana)
        let halfwidthKatakana = TyperetRomajiKana.katakanaToHalfwidthKatakana(katakana)
        let fullwidthASCII = TyperetRomajiKana.asciiToFullwidth(rawBuffer)
        let asciiReading = rawBuffer.lowercased()

        var staticCandidates: [String] = []
        if let staticDictionary {
            staticCandidates = buildStaticCandidates(
                hiragana: hiragana,
                dictionary: staticDictionary
            )
        }

        var output: [String] = []
        var seen = Set<String>()
        func append(_ candidate: String) {
            guard !candidate.isEmpty, seen.insert(candidate).inserted else {
                return
            }
            output.append(candidate)
        }

        // 1. Enabled user dictionary matches (kana reading and lowercase ASCII reading).
        for entry in userDictionaryEntries where entry.enabled {
            if entry.reading == hiragana || entry.reading == asciiReading {
                append(entry.surface)
            }
        }

        // 2. Top 3 static dictionary candidates (exact first, then simple stem
        // fallback).  Skip candidates already emitted from the user dictionary
        // and skip kana/width/raw duplicates so they cannot consume the early
        // static slots ahead of genuinely distinct kanji candidates.
        let reservedEarlyCandidates: Set<String> = [
            hiragana,
            katakana,
            halfwidthKatakana,
            fullwidthASCII,
            rawBuffer
        ]
        var addedInitialStaticCount = 0
        for candidate in staticCandidates {
            if addedInitialStaticCount >= options.initialStaticCandidateCount {
                break
            }
            guard !seen.contains(candidate), !reservedEarlyCandidates.contains(candidate) else {
                continue
            }
            append(candidate)
            addedInitialStaticCount += 1
        }

        // 3. Converted hiragana reading (defer to final slot if unchanged from raw).
        if hiragana != rawBuffer {
            append(hiragana)
        }

        // 4. Converted full-width katakana reading (defer to final slot if unchanged from raw).
        if katakana != rawBuffer {
            append(katakana)
        }

        // 5. Remaining static candidates, already bounded by maxStaticCandidates.
        // Entries matching trailing width/raw slots are deferred to keep the
        // tail order consistent.
        for candidate in staticCandidates
            where candidate != rawBuffer
                && candidate != halfwidthKatakana
                && candidate != fullwidthASCII
        {
            append(candidate)
        }

        // 6. Converted half-width katakana reading (defer to final slot if unchanged from raw).
        if halfwidthKatakana != rawBuffer {
            append(halfwidthKatakana)
        }

        // 7. Full-width alphanumeric / ASCII conversion.
        if fullwidthASCII != rawBuffer {
            append(fullwidthASCII)
        }

        // 8. Raw ASCII input as typed.
        append(rawBuffer)

        return output
    }

    private func buildStaticCandidates(
        hiragana: String,
        dictionary: TyperetStaticDictionary
    ) -> [String] {
        var candidates: [String] = []
        var seen = Set<String>()
        func append(_ candidate: String) {
            guard !candidate.isEmpty,
                  candidates.count < options.maxStaticCandidates,
                  seen.insert(candidate).inserted
            else {
                return
            }
            candidates.append(candidate)
        }

        for surface in dictionary.lookup(hiragana) {
            append(surface)
        }
        guard !hiragana.isEmpty else {
            return candidates
        }
        if candidates.count < options.maxStaticCandidates {
            for fallback in Self.prefixFallbackCandidates(
                hiragana: hiragana,
                dictionary: dictionary,
                options: options
            ) {
                append(fallback)
                if candidates.count >= options.maxStaticCandidates {
                    break
                }
            }
        }
        return candidates
    }

    /// Closed set of Japanese verb/adjective inflection endings accepted by the
    /// simple stem fallback so unknown words (e.g. `たいぷれっと`) are never
    /// split into unrelated noun prefixes (`対ぷれっと`).
    private static let validConjugationSuffixes: Set<String> = [
        "て", "で", "た", "だ", "る", "れ", "ろ", "う", "い", "く", "け", "す", "せ", "つ", "ぬ", "ね", "ば", "ず",
        "ない", "なく", "なかった", "ます", "まし", "ました", "ません",
        "てる", "てた", "でる", "でた", "ている", "ていた", "でいる", "でいた",
        "れる", "れた", "れて", "られる", "られた", "られて",
        "せる", "せた", "せて", "させる", "させた", "させて",
        "たい", "たく", "たかった", "よう", "たら", "だら", "たり", "だり",
        "ながら", "つつ", "そう", "すぎ", "すぎる", "すぎた",
        "かった", "くて", "くない", "くなかった", "ければ",
        "ちゃう", "ちゃった", "じゃう", "じゃった", "ておく", "とく", "てみる", "てしまう"
    ]

    /// Simple conjugation/okurigana fallback: look up dictionary stems of at
    /// least two kana whose remaining suffix is a recognized inflection ending
    /// and whose surface already carries okurigana (mixed kanji + trailing
    /// hiragana, e.g. `書い` + `て` -> `書いて`, `食べ` + `た` -> `食べた`).
    public static func prefixFallbackCandidates(
        hiragana: String,
        dictionary: TyperetStaticDictionary,
        options: TyperetCandidateGenerationOptions = TyperetCandidateGenerationOptions()
    ) -> [String] {
        let characters = Array(hiragana)
        guard characters.count >= 3, options.maxFallbackCandidates > 0 else {
            return []
        }

        var output: [String] = []
        var seen = Set<String>()

        var prefixLength = characters.count - 1
        while prefixLength >= 2 && output.count < options.maxFallbackCandidates {
            let suffix = String(characters[prefixLength...])
            if validConjugationSuffixes.contains(suffix) {
                let prefix = String(characters[0..<prefixLength])
                let surfaces = dictionary.lookup(prefix)
                var added = 0
                for surface in surfaces {
                    if output.count >= options.maxFallbackCandidates
                        || added >= options.maxFallbackCandidatesPerPrefix {
                        break
                    }
                    guard !surface.isEmpty,
                          !isKanaOnly(surface),
                          endsWithHiragana(surface)
                    else {
                        continue
                    }
                    let candidate = surface + suffix
                    guard !candidate.isEmpty, seen.insert(candidate).inserted else {
                        continue
                    }
                    output.append(candidate)
                    added += 1
                }
            }
            prefixLength -= 1
        }

        return output
    }

    private static func isKanaOnly(_ surface: String) -> Bool {
        surface.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            return (0x3040...0x309F).contains(value)
                || (0x30A0...0x30FF).contains(value)
                || value == 0x30FC
        }
    }

    private static func endsWithHiragana(_ surface: String) -> Bool {
        guard let last = surface.unicodeScalars.last else {
            return false
        }
        return (0x3041...0x3096).contains(last.value)
    }
}
