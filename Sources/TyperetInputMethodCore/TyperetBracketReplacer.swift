import Foundation

public struct TyperetBracketPair: Equatable, Hashable, Sendable {
    public let open: String
    public let close: String
    public let label: String

    public init(open: String, close: String, label: String) {
        self.open = open
        self.close = close
        self.label = label
    }

    public var displayPair: String {
        open + close
    }

    public var candidateDisplayText: String {
        "\(displayPair)  \(label)"
    }

    public static let all: [TyperetBracketPair] = [
        TyperetBracketPair(open: "「", close: "」", label: "かぎ"),
        TyperetBracketPair(open: "『", close: "』", label: "二重かぎ"),
        TyperetBracketPair(open: "（", close: "）", label: "全角丸"),
        TyperetBracketPair(open: "(", close: ")", label: "半角丸"),
        TyperetBracketPair(open: "【", close: "】", label: "すみつき"),
        TyperetBracketPair(open: "[", close: "]", label: "半角角"),
        TyperetBracketPair(open: "［", close: "］", label: "全角角"),
        TyperetBracketPair(open: "{", close: "}", label: "半角波"),
        TyperetBracketPair(open: "｛", close: "｝", label: "全角波"),
        TyperetBracketPair(open: "〈", close: "〉", label: "山"),
        TyperetBracketPair(open: "《", close: "》", label: "二重山"),
        TyperetBracketPair(open: "〔", close: "〕", label: "亀甲"),
        TyperetBracketPair(open: "<", close: ">", label: "半角山"),
        TyperetBracketPair(open: "＜", close: "＞", label: "全角山")
    ]

    public static func candidates(excluding current: TyperetBracketPair) -> [TyperetBracketPair] {
        all.filter { $0 != current }
    }
}

public enum TyperetBracketSide: Equatable, Sendable {
    case open
    case close
}

public struct TyperetBracketToken: Equatable, Sendable {
    public let pair: TyperetBracketPair
    public let side: TyperetBracketSide

    public init(pair: TyperetBracketPair, side: TyperetBracketSide) {
        self.pair = pair
        self.side = side
    }

    public static func match(singleUTF16Unit text: String) -> TyperetBracketToken? {
        guard text.utf16.count == 1 else {
            return nil
        }
        for pair in TyperetBracketPair.all {
            if text == pair.open {
                return TyperetBracketToken(pair: pair, side: .open)
            }
            if text == pair.close {
                return TyperetBracketToken(pair: pair, side: .close)
            }
        }
        return nil
    }
}

public enum TyperetBracketMatchKind: Equatable, Sendable {
    case paired(openRange: NSRange, closeRange: NSRange, innerText: String)
    case single(range: NSRange, side: TyperetBracketSide)
}

public enum TyperetBracketMarkedMode: Equatable, Sendable {
    case fullSpan
    case anchorOnly(anchorSide: TyperetBracketSide, oppositeRange: NSRange)
}

public struct TyperetBracketTarget: Equatable, Sendable {
    public static let maxFullSpanMarkedLength = 128

    public let pair: TyperetBracketPair
    public let anchorRange: NSRange
    public let kind: TyperetBracketMatchKind

    public init(pair: TyperetBracketPair, anchorRange: NSRange, kind: TyperetBracketMatchKind) {
        self.pair = pair
        self.anchorRange = anchorRange
        self.kind = kind
    }

    public var hasMatchingPair: Bool {
        if case .paired = kind {
            return true
        }
        return false
    }

    public var fullRange: NSRange {
        switch kind {
        case .paired(let openRange, let closeRange, _):
            return NSRange(
                location: openRange.location,
                length: closeRange.upperBound - openRange.location
            )
        case .single(let range, _):
            return range
        }
    }

    public var expectedOriginalText: String {
        switch kind {
        case .paired(_, _, let innerText):
            return pair.open + innerText + pair.close
        case .single(_, let side):
            return side == .open ? pair.open : pair.close
        }
    }

    public var containsObjectReplacementCharacter: Bool {
        switch kind {
        case .paired(_, _, let innerText):
            return innerText.contains("\u{FFFC}")
        case .single:
            return false
        }
    }

    public var preferredMarkedMode: TyperetBracketMarkedMode {
        guard case .paired(let openRange, let closeRange, let innerText) = kind else {
            return .fullSpan
        }
        let useAnchorOnly = containsObjectReplacementCharacter
            || innerText.contains(where: \.isNewline)
            || fullRange.length > Self.maxFullSpanMarkedLength
        guard useAnchorOnly else {
            return .fullSpan
        }
        if anchorRange == openRange {
            return .anchorOnly(anchorSide: .open, oppositeRange: closeRange)
        }
        return .anchorOnly(anchorSide: .close, oppositeRange: openRange)
    }

    public var initialMarkedReplacementRange: NSRange {
        switch preferredMarkedMode {
        case .fullSpan:
            return fullRange
        case .anchorOnly:
            return anchorRange
        }
    }

    public var originalMarkedText: String {
        markedText(for: pair)
    }

    public func markedText(for newPair: TyperetBracketPair) -> String {
        switch preferredMarkedMode {
        case .fullSpan:
            return replacementText(for: newPair)
        case .anchorOnly(let anchorSide, _):
            return anchorSide == .open ? newPair.open : newPair.close
        }
    }

    public func oppositeBracketUpdate(
        for newPair: TyperetBracketPair
    ) -> (range: NSRange, expectedOriginal: String, replacement: String)? {
        guard case .anchorOnly(let anchorSide, let oppositeRange) = preferredMarkedMode else {
            return nil
        }
        let oppositeSide: TyperetBracketSide = (anchorSide == .open) ? .close : .open
        let expectedOriginal = oppositeSide == .open ? pair.open : pair.close
        let replacement = oppositeSide == .open ? newPair.open : newPair.close
        return (oppositeRange, expectedOriginal, replacement)
    }

    public func replacementText(for newPair: TyperetBracketPair) -> String {
        switch kind {
        case .paired(_, _, let innerText):
            return newPair.open + innerText + newPair.close
        case .single(_, let side):
            return side == .open ? newPair.open : newPair.close
        }
    }
}

public struct TyperetBracketPickerSession: Equatable, Sendable {
    public let target: TyperetBracketTarget
    public let candidates: [TyperetBracketPair]
    public private(set) var selectedIndex: Int

    public init?(target: TyperetBracketTarget) {
        let candidates = TyperetBracketPair.candidates(excluding: target.pair)
        guard !candidates.isEmpty else {
            return nil
        }
        self.target = target
        self.candidates = candidates
        self.selectedIndex = 0
    }

    public var selectedPair: TyperetBracketPair {
        candidates[selectedIndex]
    }

    public var candidateList: [String] {
        candidates.map(\.candidateDisplayText)
    }

    public var selectedMarkedText: String {
        target.markedText(for: selectedPair)
    }

    public mutating func selectNext() {
        guard !candidates.isEmpty else {
            return
        }
        selectedIndex = (selectedIndex + 1) % candidates.count
    }

    public mutating func selectPrevious() {
        guard !candidates.isEmpty else {
            return
        }
        selectedIndex = (selectedIndex - 1 + candidates.count) % candidates.count
    }

    @discardableResult
    public mutating func selectCandidate(matching candidateText: String) -> Bool {
        guard let index = candidates.firstIndex(where: {
            $0.candidateDisplayText == candidateText || $0.displayPair == candidateText
        }) else {
            return false
        }
        selectedIndex = index
        return true
    }

    public func pair(forDigit digit: Int) -> TyperetBracketPair? {
        let index = digit - 1
        guard digit >= 1 && digit <= 9 && index < candidates.count else {
            return nil
        }
        return candidates[index]
    }
}

public enum TyperetBracketReplacer {
    public static let defaultScanLimit = 4096

    public static func matchWrappedSelection(text: String, range: NSRange) -> TyperetBracketTarget? {
        let utf16 = Array(text.utf16)
        guard utf16.count >= 2,
              range.location != NSNotFound,
              range.length == utf16.count
        else {
            return nil
        }
        let firstText = String(decoding: [utf16[0]], as: UTF16.self)
        let lastText = String(decoding: [utf16[utf16.count - 1]], as: UTF16.self)
        guard let openToken = TyperetBracketToken.match(singleUTF16Unit: firstText),
              openToken.side == .open,
              lastText == openToken.pair.close,
              let openUnit = openToken.pair.open.utf16.first,
              let closeUnit = openToken.pair.close.utf16.first
        else {
            return nil
        }

        var depth = 0
        for index in 0..<utf16.count {
            let unit = utf16[index]
            if unit == openUnit {
                depth += 1
            } else if unit == closeUnit {
                depth -= 1
                if depth == 0 && index != utf16.count - 1 {
                    return nil
                }
                if depth < 0 {
                    return nil
                }
            }
        }
        guard depth == 0 else {
            return nil
        }

        let innerText = utf16.count > 2
            ? String(decoding: utf16[1..<(utf16.count - 1)], as: UTF16.self)
            : ""
        let openRange = NSRange(location: range.location, length: 1)
        let closeRange = NSRange(location: range.location + utf16.count - 1, length: 1)
        return TyperetBracketTarget(
            pair: openToken.pair,
            anchorRange: openRange,
            kind: .paired(openRange: openRange, closeRange: closeRange, innerText: innerText)
        )
    }

    public static func findMatchingCloseOffsetUTF16(
        in afterText: String,
        pair: TyperetBracketPair
    ) -> Int? {
        guard let openUnit = pair.open.utf16.first,
              let closeUnit = pair.close.utf16.first
        else {
            return nil
        }
        var depth = 1
        var offset = 0
        for unit in afterText.utf16 {
            if unit == openUnit {
                depth += 1
            } else if unit == closeUnit {
                depth -= 1
                if depth == 0 {
                    return offset
                }
            }
            offset += 1
        }
        return nil
    }

    public static func findMatchingOpenOffsetUTF16(
        in beforeText: String,
        pair: TyperetBracketPair
    ) -> Int? {
        guard let openUnit = pair.open.utf16.first,
              let closeUnit = pair.close.utf16.first
        else {
            return nil
        }
        let units = Array(beforeText.utf16)
        var depth = 1
        var index = units.count - 1
        while index >= 0 {
            let unit = units[index]
            if unit == closeUnit {
                depth += 1
            } else if unit == openUnit {
                depth -= 1
                if depth == 0 {
                    return index
                }
            }
            index -= 1
        }
        return nil
    }

    public static func resolveTarget(
        selectedRange: NSRange,
        readSubstring: (NSRange) -> String?,
        readBefore: (_ endLocation: Int, _ maxLength: Int) -> (location: Int, text: String)?,
        readAfter: (_ startLocation: Int, _ maxLength: Int) -> String?,
        scanLimit: Int = defaultScanLimit
    ) -> TyperetBracketTarget? {
        guard selectedRange.location != NSNotFound,
              selectedRange.length != NSNotFound
        else {
            return nil
        }

        let targetRange: NSRange
        let token: TyperetBracketToken

        if selectedRange.length > 0 {
            if selectedRange.length == 1 {
                guard let selectedText = readSubstring(selectedRange),
                      let matched = TyperetBracketToken.match(singleUTF16Unit: selectedText)
                else {
                    return nil
                }
                targetRange = selectedRange
                token = matched
            } else if selectedRange.length <= scanLimit + 2 {
                guard let selectedText = readSubstring(selectedRange) else {
                    return nil
                }
                return matchWrappedSelection(text: selectedText, range: selectedRange)
            } else {
                return nil
            }
        } else {
            guard selectedRange.location > 0 else {
                return nil
            }
            let precedingRange = NSRange(location: selectedRange.location - 1, length: 1)
            guard let precedingText = readSubstring(precedingRange),
                  let matched = TyperetBracketToken.match(singleUTF16Unit: precedingText)
            else {
                return nil
            }
            targetRange = precedingRange
            token = matched
        }

        return resolvePair(
            token: token,
            at: targetRange,
            readSubstring: readSubstring,
            readBefore: readBefore,
            readAfter: readAfter,
            scanLimit: max(1, scanLimit)
        )
    }

    private static func resolvePair(
        token: TyperetBracketToken,
        at targetRange: NSRange,
        readSubstring: (NSRange) -> String?,
        readBefore: (_ endLocation: Int, _ maxLength: Int) -> (location: Int, text: String)?,
        readAfter: (_ startLocation: Int, _ maxLength: Int) -> String?,
        scanLimit: Int
    ) -> TyperetBracketTarget {
        switch token.side {
        case .open:
            let afterStart = targetRange.upperBound
            if let afterText = readAfter(afterStart, scanLimit),
               let closeOffset = findMatchingCloseOffsetUTF16(in: afterText, pair: token.pair) {
                let closeRange = NSRange(location: afterStart + closeOffset, length: 1)
                if readSubstring(closeRange) == token.pair.close {
                    let units = Array(afterText.utf16)
                    let innerText = closeOffset > 0
                        ? String(decoding: units[0..<closeOffset], as: UTF16.self)
                        : ""
                    return TyperetBracketTarget(
                        pair: token.pair,
                        anchorRange: targetRange,
                        kind: .paired(
                            openRange: targetRange,
                            closeRange: closeRange,
                            innerText: innerText
                        )
                    )
                }
            }
            return TyperetBracketTarget(
                pair: token.pair,
                anchorRange: targetRange,
                kind: .single(range: targetRange, side: .open)
            )

        case .close:
            if targetRange.location > 0,
               let before = readBefore(targetRange.location, scanLimit),
               before.location >= 0,
               before.location + before.text.utf16.count == targetRange.location,
               let openOffset = findMatchingOpenOffsetUTF16(in: before.text, pair: token.pair) {
                let openRange = NSRange(location: before.location + openOffset, length: 1)
                if readSubstring(openRange) == token.pair.open {
                    let units = Array(before.text.utf16)
                    let innerStart = openOffset + 1
                    let innerText = innerStart < units.count
                        ? String(decoding: units[innerStart..<units.count], as: UTF16.self)
                        : ""
                    return TyperetBracketTarget(
                        pair: token.pair,
                        anchorRange: targetRange,
                        kind: .paired(
                            openRange: openRange,
                            closeRange: targetRange,
                            innerText: innerText
                        )
                    )
                }
            }
            return TyperetBracketTarget(
                pair: token.pair,
                anchorRange: targetRange,
                kind: .single(range: targetRange, side: .close)
            )
        }
    }
}
