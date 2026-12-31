import Foundation

/// Match normalized user entries against this conversion chunk only. The gateway
/// rechecks the boundaries and applies its own Gemma token and entry budgets.
enum TyperetCloudDictionary {
    static func matches(_ entries: [TyperetUserDictionaryEntry], rawInput: String) -> [TyperetUserDictionaryEntry] {
        // The public API rejects chunks longer than 400 Unicode scalars.
        guard !entries.isEmpty, !rawInput.isEmpty, rawInput.unicodeScalars.count <= 400 else { return [] }
        let raw = Array(rawInput.lowercased())
        let projection = TyperetDictionaryProjection(rawInput)
        let kana = projection.text
        let rawStarts = Dictionary(grouping: raw.indices, by: { raw[$0] })
        let kanaStarts = Dictionary(grouping: kana.indices, by: { kana[$0] })
        var readings: [String] = []
        var groups: [String: [TyperetUserDictionaryEntry]] = [:]
        var seen: [String: Set<String>] = [:]
        for entry in entries where entry.enabled {
            let reading = entry.reading
            guard let first = reading.first else { continue }
            if groups[reading] == nil {
                let ascii = first.isASCII
                guard let starts = ascii ? rawStarts[first] : kanaStarts[first] else { continue }
                let text = ascii ? raw : kana
                let length = reading.count
                guard starts.contains(where: { start in
                    let end = start + length
                    guard end <= text.count, text[start..<end].elementsEqual(reading) else { return false }
                    if ascii { return asciiMatch(raw, start, end) }
                    return !projection.blockedEnds.contains(end) && kanaMatch(kana, start, end)
                }) else { continue }
                readings.append(reading)
            }
            if seen[reading, default: []].insert(entry.surface).inserted {
                groups[reading, default: []].append(entry)
            }
        }
        // Stable sorting preserves the gateway's first-occurrence tie break.
        return readings.sorted { $0.count > $1.count }.flatMap { groups[$0] ?? [] }
    }

    private static func asciiMatch(_ raw: [Character], _ start: Int, _ end: Int) -> Bool {
        func tokenEdge(_ i: Int) -> Bool {
            i == 0 || i == raw.count || !raw[i - 1].asciiAlphanumeric || !raw[i].asciiAlphanumeric
        }
        let length = end - start
        if length == 1 { return tokenEdge(start) && tokenEdge(end) }
        if length == 2 && !tokenEdge(start) && !tokenEdge(end) { return false }

        if start > 0, raw[start - 1].asciiLetter, raw[start].asciiLetter, !raw[start - 1].vowel {
            guard raw[start - 1] == "n", !raw[start].vowel,
                  !(raw[start] == "y" && raw[start + 1].vowel) else { return false }
        }
        let last = raw[end - 1]
        guard end < raw.count, last.asciiLetter, raw[end].asciiLetter else { return true }
        let next = raw[end]
        let followedByVowel = end + 1 < raw.count && raw[end + 1].vowel
        if next == "h" && (last == "c" || last == "s") { return false }
        if last == "t" && next == "s" { return false }
        if last == "n" && next == "n" && !followedByVowel { return false }
        if !last.vowel && next == "y" && followedByVowel { return false }
        guard startsMora(raw[end...]) else { return false }
        if last.vowel { return true }
        if next.vowel { return length >= 4 }
        if length != 2 { return true }
        return asciiParticles.contains { particle in
            raw[end...].starts(with: particle) && startsMora(raw[(end + particle.count)...])
        }
    }

    private static let asciiParticles = [
        "kara", "made", "yori", "no", "wo", "wa", "ha", "ga", "ni", "de", "he", "to", "mo", "ya", "ka"
    ]

    private static func startsMora(_ tail: ArraySlice<Character>) -> Bool {
        guard let a = tail.first, a.asciiLetter, !a.vowel else { return true }
        let rest = tail.dropFirst()
        guard let b = rest.first, b.asciiLetter else { return false }
        if b.vowel || (a == "n" && b == "n") { return true }
        if a == "n" || a == b { return startsMora(rest) }
        guard let c = rest.dropFirst().first, c.vowel else { return false }
        return (b == "h" && "cstdpw".contains(a))
            || (a == "t" && b == "s" && c == "u")
            || (b == "y" && "kstnhmrgzjdbpfvc".contains(a))
    }

    private static let suffixes = ["さん", "さま", "くん", "ちゃん", "たち", "から", "まで", "より"]

    private static func kanaMatch(_ text: [Character], _ start: Int, _ end: Int) -> Bool {
        let left: Character = start == 0 ? " " : text[start - 1]
        let right: Character = end == text.count ? " " : text[end]
        if "っッ".contains(left) || "ぁぃぅぇぉゃゅょゎァィゥェォャュョヮんンー".contains(right) { return false }
        switch end - start {
        case 1:
            return !left.kana && !right.kana
        case 2:
            guard !left.kana || "はがをにでへとものかや".contains(left) else { return false }
            return !right.kana || "はがをにでへとものやかさ".contains(right)
                || suffixes.contains { text[end...].starts(with: $0) }
        default:
            return true
        }
    }
}

private extension Character {
    var asciiLetter: Bool { isASCII && isLetter }
    var asciiAlphanumeric: Bool { isASCII && (isLetter || isNumber) }
    var vowel: Bool { "aeiou".contains(self) }
    var kana: Bool {
        guard let code = unicodeScalars.first?.value else { return false }
        return (0x3041...0x3096).contains(code) || (0x30A1...0x30F6).contains(code)
    }
}
