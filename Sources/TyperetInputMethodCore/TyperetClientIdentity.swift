import Foundation

/// Identity of an IMK client application process.
///
/// `IMKTextInput.uniqueClientIdentifierString()` is documented as a wrapper around
/// `NSProcessInfo.globallyUniqueString` and returns a new value on every call, so it
/// cannot be used for stable matching or cache keys.
public struct TyperetClientIdentity: Equatable, Sendable {
    public var bundleIdentifier: String
    public var processIdentifier: Int32?

    public init(
        bundleIdentifier: String,
        processIdentifier: Int32? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.processIdentifier = processIdentifier
    }
}

public enum TyperetClientIdentityMatcher {
    public static func matches(
        expected: TyperetClientIdentity?,
        current: TyperetClientIdentity?
    ) -> Bool {
        guard let expected, let current else {
            return false
        }
        guard isUsableIdentifier(expected.bundleIdentifier),
              isUsableIdentifier(current.bundleIdentifier)
        else {
            return false
        }
        return expected.bundleIdentifier == current.bundleIdentifier
            && expected.processIdentifier == current.processIdentifier
    }

    public static func directCommandIdentifier(_ identity: TyperetClientIdentity) -> String? {
        guard isUsableIdentifier(identity.bundleIdentifier) else {
            return nil
        }
        let pid = identity.processIdentifier.map(String.init) ?? "-1"
        return "\(identity.bundleIdentifier)#\(pid)"
    }

    private static func isUsableIdentifier(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.lowercased() != "unknown"
    }
}

public struct TyperetEditingContextClientCacheKey: Hashable, Sendable {
    public var bundleIdentifier: String
    public var processIdentifier: Int32?

    public init(
        bundleIdentifier: String,
        processIdentifier: Int32?
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.processIdentifier = processIdentifier
    }
}
