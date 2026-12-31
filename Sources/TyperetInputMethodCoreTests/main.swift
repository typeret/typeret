import Foundation
import TyperetInputMethodCore

private struct TestFailure: Error, CustomStringConvertible {
    var message: String

    var description: String {
        message
    }
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        throw TestFailure(message: message)
    }
}

private func require<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else {
        throw TestFailure(message: message)
    }
    return value
}

private func run(_ name: String, _ test: () throws -> Void) rethrows {
    try test()
    print("ok \(name)")
}

private func runAsync(_ name: String, _ test: () async throws -> Void) async rethrows {
    try await test()
    print("ok \(name)")
}

private func expectJSONEqual(_ actual: Any, _ expected: Any, _ message: String) throws {
    let actualData = try JSONSerialization.data(withJSONObject: actual, options: [.sortedKeys])
    let expectedData = try JSONSerialization.data(withJSONObject: expected, options: [.sortedKeys])
    guard actualData == expectedData else {
        let actualText = String(data: actualData, encoding: .utf8) ?? "<invalid>"
        let expectedText = String(data: expectedData, encoding: .utf8) ?? "<invalid>"
        throw TestFailure(message: "\(message)\nactual: \(actualText)\nexpected: \(expectedText)")
    }
}

private final class TestURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?

    static func setHandler(_ newHandler: Handler?) {
        lock.lock()
        defer { lock.unlock() }
        handler = newHandler
    }

    private static func currentHandler() -> Handler? {
        lock.lock()
        defer { lock.unlock() }
        return handler
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.currentHandler() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

try run("raw input is kept as typed and space is inserted") {
    let session = TyperetInputSession()
    session.insert("feature")
    session.insert(" ")
    session.insert("flag")
    try expect(session.displayText() == "feature flag", "raw input should preserve ASCII spaces")
    try expect(session.snapshot.cursorPosition == 12, "cursor should follow the inserted text")
}

try run("markdown direct prefix commits only completed line-start prefixes") {
    let session = TyperetInputSession()
    session.insert("# ")
    let decision = try require(
        session.commitMarkdownDirectPrefixAndClear(isLineStart: true, isCheckboxContinuation: false),
        "line-start heading prefix should commit"
    )
    try expect(decision.commitText == "# ", "heading prefix should be committed as typed")
    try expect(session.snapshot.rawBuffer.isEmpty, "session should clear after direct prefix commit")

    session.insert("# ")
    try expect(
        session.commitMarkdownDirectPrefixAndClear(isLineStart: false, isCheckboxContinuation: false) == nil,
        "prefix should not commit outside line start"
    )
}

try run("markdown checkbox continuation commits after bullet prefix") {
    let session = TyperetInputSession()
    session.insert("[ ] ")
    let decision = try require(
        session.commitMarkdownDirectPrefixAndClear(isLineStart: false, isCheckboxContinuation: true),
        "checkbox continuation should commit"
    )
    try expect(decision.commitText == "[ ] ", "checkbox prefix should be committed as typed")
    try expect(session.snapshot.rawBuffer.isEmpty, "session should clear after checkbox commit")
}

try run("direct command token context works outside line start") {
    try expect(TyperetInputSession.isDirectCommandTokenContext(beforeCursor: "hello /cmd"), "token after space")
    try expect(TyperetInputSession.isDirectCommandTokenContext(beforeCursor: "line\n$cmd"), "token at line start")
    try expect(!TyperetInputSession.isDirectCommandTokenContext(beforeCursor: "embedded/cmd"), "embedded prefix rejected")
    try expect(!TyperetInputSession.isDirectCommandTokenContext(beforeCursor: "hello /cmd arg"), "finished token rejected")
}

try run("direct command forwarding tolerates one-key cursor lag") {
    var state = try require(
        TyperetDirectCommandForwardingState(
            clientIdentifier: "client",
            cursorLocation: 4,
            forwardedUTF16Length: 1
        ),
        "state should be created"
    )
    try expect(state.accepts(clientIdentifier: "client", cursorLocation: 5), "expected cursor accepted")
    try expect(state.accepts(clientIdentifier: "client", cursorLocation: 4), "one-key lag accepted")
    try expect(!state.accepts(clientIdentifier: "client", cursorLocation: 7), "unrelated cursor rejected")
    try expect(!state.accepts(clientIdentifier: "other", cursorLocation: 5), "client change rejected")
    state.recordForwardedUTF16Length(2)
    try expect(state.expectedCursorLocation == 7, "expected cursor should advance")
}

try run("enter commits raw input when no conversion result exists") {
    let session = TyperetInputSession()
    session.insert("kyou")
    let snapshot = session.snapshot
    try expect(snapshot.rawBuffer == "kyou", "raw buffer mismatch")
    let decision = try require(session.enterDecision(), "raw commit decision")
    _ = session.clear()
    try expect(decision.commitText == "kyou", "raw commit should use raw input")
}

try run("slow conversion commits result for matching unchanged raw input") {
    let session = TyperetInputSession()
    session.insert("kyouhakaigigaaru")
    let request = try require(session.enqueueFinalEnterRequest().request, "slow request should start")
    let completion = try require(
        session.completeConversionRequest(
            id: request.id,
            rawPrefix: request.rawPrefix,
            commitText: "  今日は会議がある。 \n"
        ),
        "slow commit decision"
    )
    try expect(completion.decision.commitText == "今日は会議がある。", "result should be trimmed")
    try expect(session.snapshot.rawBuffer.isEmpty, "raw input should be consumed")
}

try run("slow result preserves raw suffix appended while waiting") {
    let session = TyperetInputSession()
    session.insert("kyou")
    let request = try require(session.enqueueFinalEnterRequest().request, "slow request should start")
    session.insert("haka")
    let completion = try require(
        session.completeConversionRequest(
            id: request.id,
            rawPrefix: request.rawPrefix,
            commitText: "今日"
        ),
        "slow commit should preserve appended suffix"
    )
    try expect(completion.decision.commitText == "今日", "converted prefix mismatch")
    try expect(session.snapshot.rawBuffer == "haka", "appended suffix should remain as raw input")
}

try run("stale slow result is discarded after composition clear or rewrite") {
    let session = TyperetInputSession()
    session.insert("abc")
    let request = try require(session.enqueueFinalEnterRequest().request, "slow request should start")
    session.insert("x")
    try expect(
        session.completeConversionRequest(id: request.id, rawPrefix: request.rawPrefix, commitText: "記") != nil,
        "prefix match should still apply"
    )

    session.clear()
    session.insert("abc")
    let secondRequest = try require(session.enqueueFinalEnterRequest().request, "second slow request")
    session.clear()
    try expect(
        session.completeConversionRequest(id: secondRequest.id, rawPrefix: secondRequest.rawPrefix, commitText: "記") == nil,
        "cleared request must be rejected"
    )
}

try run("stale slow request id cannot commit after a newer request starts") {
    let session = TyperetInputSession()
    session.insert("abc")
    let first = try require(session.enqueueFinalEnterRequest().request, "first slow request should start")
    session.invalidatePendingConversions()
    session.insert("d")
    let second = try require(session.enqueueFinalEnterRequest().request, "second slow request should start")
    try expect(first.id != second.id, "slow request ids must advance")
    try expect(second.rawPrefix == "abcd", "second request raw input mismatch")
    try expect(
        session.completeConversionRequest(
            id: first.id,
            rawPrefix: first.rawPrefix,
            commitText: "古い結果"
        ) == nil,
        "stale id=1 response must be discarded even when the old raw input is a prefix"
    )
    try expect(session.snapshot.rawBuffer == "abcd", "raw input must remain unchanged after stale response")
    try expect(session.activeSlowRequestForCurrentInput()?.id == second.id, "new active request must remain")
    let completion = try require(
        session.completeConversionRequest(
            id: second.id,
            rawPrefix: second.rawPrefix,
            commitText: "新しい結果"
        ),
        "id=2 response should commit"
    )
    try expect(completion.decision.commitText == "新しい結果", "id=2 commit text mismatch")
    try expect(session.snapshot.rawBuffer.isEmpty, "id=2 should consume raw input")
}

try run("cancelling an older slow request id does not clear the active request") {
    let session = TyperetInputSession()
    session.insert("abc")
    let first = try require(session.enqueueFinalEnterRequest().request, "first slow request should start")
    session.invalidatePendingConversions()
    session.insert("d")
    let second = try require(session.enqueueFinalEnterRequest().request, "second slow request should start")
    session.cancelSlowRequest(id: first.id, rawInput: first.rawPrefix)
    try expect(
        session.activeSlowRequestForCurrentInput()?.id == second.id,
        "old cancel must not clear the newer active slow request"
    )
    let completion = try require(
        session.completeConversionRequest(
            id: second.id,
            rawPrefix: second.rawPrefix,
            commitText: "変換"
        ),
        "newer active request should still complete after old cancel"
    )
    try expect(completion.decision.commitText == "変換", "commit text mismatch")
}

try run("slow request ids stay strictly monotonic across repeated clears") {
    let session = TyperetInputSession()
    session.insert("abc")
    let first = try require(session.enqueueFinalEnterRequest().request, "first slow request should start")
    let afterClear1 = session.clear().activeSlowRequestID
    let afterClear2 = session.clear().activeSlowRequestID
    session.insert("def")
    let second = try require(session.enqueueFinalEnterRequest().request, "second slow request should start")
    try expect(afterClear1 > first.id, "first clear must advance activeSlowRequestID")
    try expect(afterClear2 > afterClear1, "second clear must advance activeSlowRequestID")
    try expect(
        second.id > afterClear2,
        "new slow request id must never regress or collide with cleared ids"
    )
}

try run("client identity matching requires bundle and pid") {
    let expected = TyperetClientIdentity(
        bundleIdentifier: "com.example.Editor",
        processIdentifier: 4242
    )
    let same = TyperetClientIdentity(
        bundleIdentifier: "com.example.Editor",
        processIdentifier: 4242
    )
    let otherProcess = TyperetClientIdentity(
        bundleIdentifier: "com.example.Editor",
        processIdentifier: 9999
    )
    let otherBundle = TyperetClientIdentity(
        bundleIdentifier: "com.example.Browser",
        processIdentifier: 4242
    )
    try expect(TyperetClientIdentityMatcher.matches(expected: expected, current: same), "identical clients must match")
    try expect(
        !TyperetClientIdentityMatcher.matches(expected: expected, current: otherProcess),
        "different processIdentifier must be rejected"
    )
    try expect(
        !TyperetClientIdentityMatcher.matches(expected: expected, current: otherBundle),
        "different bundleIdentifier must be rejected"
    )
    try expect(
        !TyperetClientIdentityMatcher.matches(expected: nil, current: same),
        "missing expected source must reject client matching"
    )
    try expect(
        !TyperetClientIdentityMatcher.matches(expected: expected, current: nil),
        "missing current source must reject client matching"
    )
    let unknown = TyperetClientIdentity(
        bundleIdentifier: "unknown",
        processIdentifier: 4242
    )
    try expect(
        !TyperetClientIdentityMatcher.matches(expected: unknown, current: unknown),
        "unknown bundleIdentifier must not be treated as a safe match"
    )
    let directA = try require(
        TyperetClientIdentityMatcher.directCommandIdentifier(expected),
        "valid client must produce direct command identifier"
    )
    let directB = try require(
        TyperetClientIdentityMatcher.directCommandIdentifier(otherProcess),
        "valid client must produce direct command identifier"
    )
    try expect(directA.contains("4242"), "direct command identifier must include process identifier")
    try expect(directA != directB, "direct command identifiers must distinguish processes")
    try expect(
        TyperetClientIdentityMatcher.directCommandIdentifier(unknown) == nil,
        "unknown bundle identifier must not produce a direct command identifier"
    )
}

try run("editing context cache key stays stable per bundle and pid") {
    let keyA = TyperetEditingContextClientCacheKey(
        bundleIdentifier: "com.example.Editor",
        processIdentifier: 4242
    )
    let keyA2 = TyperetEditingContextClientCacheKey(
        bundleIdentifier: "com.example.Editor",
        processIdentifier: 4242
    )
    let keyB = TyperetEditingContextClientCacheKey(
        bundleIdentifier: "com.example.Editor",
        processIdentifier: 9999
    )
    try expect(keyA == keyA2, "identical cache keys must match")
    try expect(keyA != keyB, "different processes must not share cache key")
}

try run("cancelled slow request can be retried") {
    let session = TyperetInputSession()
    session.insert("abc")
    let request = try require(session.enqueueFinalEnterRequest().request, "slow request should start")
    session.cancelSlowRequest(id: request.id, rawInput: request.rawPrefix)
    try expect(session.activeSlowRequestForCurrentInput() == nil, "active request should clear")
    let retry = try require(session.enqueueFinalEnterRequest().request, "request should be possible again")
    try expect(retry.rawPrefix == "abc", "raw input mismatch on retry")
}

try run("backspace invalidates active slow request and cursor movement edits inside raw input") {
    let session = TyperetInputSession()
    session.insert("abc")
    let request = try require(session.enqueueFinalEnterRequest().request, "slow request should start")
    session.backspace()
    try expect(session.snapshot.rawBuffer == "ab", "backspace mismatch")
    try expect(session.activeSlowRequestForCurrentInput() == nil, "edited input must invalidate active request")
    try expect(
        session.completeConversionRequest(id: request.id, rawPrefix: request.rawPrefix, commitText: "記") == nil,
        "result for removed raw prefix must be rejected"
    )

    session.insert("c")
    _ = session.moveCursorLeft()
    session.insert("X")
    try expect(session.snapshot.rawBuffer == "abXc", "insertion at cursor mismatch")
    try expect(session.displayCursorUTF16Offset() == 3, "cursor UTF-16 offset mismatch")
}

try run("editing context planner excludes marked text from surrounding ranges") {
    let planner = TyperetEditingContextPlanner()
    let plan = try require(
        planner.plan(
            documentLength: 2_000,
            markedRange: NSRange(location: 1_000, length: 5),
            selectedRange: NSRange(location: 1_002, length: 0)
        ),
        "editing context plan should exist"
    )
    try expect(plan.usedMarkedRange, "marked range should be the anchor")
    try expect(plan.beforeRange == NSRange(location: 920, length: 80), "before range should end at marked text")
    try expect(plan.afterRange == NSRange(location: 1_005, length: 80), "after range should start after marked text")
    try expect(plan.selectedRange == nil, "selection inside marked text should not become selected context")
    try expect(plan.beforeTruncated, "before range should be marked as truncated")
    try expect(plan.afterTruncated, "after range should be marked as truncated")
}

try run("editing context replacement snapshot detects retained selected text") {
    let snapshot = TyperetEditingContextReplacementSnapshot(
        range: NSRange(location: 0, length: 5),
        documentLength: 14
    )
    let retainedAnchor = snapshot.originalDocumentAnchor(
        currentDocumentLength: 14,
        markedRange: NSRange(location: 0, length: 15)
    )
    try expect(
        retainedAnchor == NSRange(location: 0, length: 5),
        "retained original document should use the replaced selection as its context anchor"
    )
    let updatedAnchor = snapshot.originalDocumentAnchor(
        currentDocumentLength: 24,
        markedRange: NSRange(location: 0, length: 15)
    )
    try expect(updatedAnchor == nil, "updated marked-text coordinates should keep the marked range anchor")
}

try run("editing context planner falls back to selected range without marked text") {
    let planner = TyperetEditingContextPlanner()
    let plan = try require(
        planner.plan(
            documentLength: 20,
            markedRange: NSRange(location: NSNotFound, length: 0),
            selectedRange: NSRange(location: 5, length: 3)
        ),
        "editing context plan should exist"
    )
    try expect(!plan.usedMarkedRange, "selected range should be the fallback anchor")
    try expect(plan.beforeRange == NSRange(location: 0, length: 5), "before range mismatch")
    try expect(plan.selectedRange == NSRange(location: 5, length: 3), "selected range mismatch")
    try expect(plan.afterRange == NSRange(location: 8, length: 12), "after range mismatch")
}

try run("editing context planner handles invalid ranges and truncation") {
    let planner = TyperetEditingContextPlanner(selectedLimit: 800)
    try expect(
        planner.plan(
            documentLength: 12,
            markedRange: NSRange(location: NSNotFound, length: 0),
            selectedRange: NSRange(location: NSNotFound, length: NSNotFound)
        ) == nil,
        "invalid marked and selected ranges should not produce a plan"
    )
    let plan = try require(
        planner.plan(
            documentLength: 2_000,
            markedRange: NSRange(location: NSNotFound, length: 0),
            selectedRange: NSRange(location: 100, length: 900)
        ),
        "editing context plan should exist"
    )
    try expect(plan.selectedRange == NSRange(location: 100, length: 800), "selected range should truncate")
    try expect(plan.selectedTruncated, "selected range should be marked as truncated")
}

try run("editing context planner can use ranges when document length is unreliable") {
    let planner = TyperetEditingContextPlanner(beforeLimit: 8, afterLimit: 8)
    try expect(
        planner.plan(
            documentLength: 0,
            markedRange: NSRange(location: 20, length: 4),
            selectedRange: NSRange(location: NSNotFound, length: 0)
        ) == nil,
        "strict plan should reject ranges beyond reliable document length"
    )
    let fallbackPlan = try require(
        planner.planFromUnreliableDocumentLength(
            documentLength: 0,
            markedRange: NSRange(location: 20, length: 4),
            selectedRange: NSRange(location: NSNotFound, length: 0)
        ),
        "fallback plan should use valid marked range"
    )
    try expect(fallbackPlan.beforeRange == NSRange(location: 12, length: 8), "fallback before range mismatch")
    try expect(fallbackPlan.afterRange == NSRange(location: 24, length: 8), "fallback after range mismatch")
}

try run("editing context fallback finds the longest readable substring") {
    let fullLength = TyperetEditingContextPlanner.largestReadableLength(
        requestedLength: 800
    ) { length in
        length <= 13
    }
    try expect(fullLength == 13, "fallback should not stop at the coarse probe")
    try expect(
        TyperetEditingContextPlanner.largestReadableLength(requestedLength: 800) { _ in false } == 0,
        "fallback should return zero when nothing is readable"
    )
}

try run("only V9 context fields reach convert, prewarm and the prewarm fingerprint") {
    let context = TyperetEditingContext(
        appName: "Zed",
        appContext: TyperetAppContext(
            windowTitle: "main.swift",
            focusedRole: "AXTextArea",
            focusedSubrole: "AXText",
            placeholder: "Type here",
            description: "local description",
            document: "https://example.invalid/?code=secret"
        ),
        hasCursorContext: true,
        before: "前の文",
        selected: "local selection",
        after: "後の文",
        beforeTruncated: true
    )
    let object = try require(context.ftServerJSONObject(), "editing context JSON")
    try expect(object["app_name"] as? String == "Zed", "app_name mismatch")
    try expect(object["window_title"] as? String == "main.swift", "window_title mismatch")
    let keys: Set<String> = ["app_name", "window_title", "before", "before_truncated", "after", "after_truncated"]
    try expect(Set(object.keys) == keys, "local AX fields or selection escaped into the cloud context")
    let client = TyperetFTClient(configuration: TyperetFTConfiguration())
    for request in [
        try client.makeURLRequest(rawInput: "test", editingContext: context),
        try client.makePrewarmURLRequest(editingContext: context)
    ] {
        let body = try JSONSerialization.jsonObject(with: try require(request.httpBody, "body")) as? [String: Any]
        try expectJSONEqual(try require(body?["editing_context"], "missing context"), object, "wire context mismatch")
    }
    let local = TyperetEditingContext(appContext: TyperetAppContext(document: "local"), selected: "local")
    try expect(local.ftServerJSONObject() == nil, "local-only fields should not trigger a context payload")
    try expect(TyperetPrewarmCoordinator.contextFingerprint(for: local) == nil, "local fingerprint")
    try expect(object["before"] as? String == "前の文", "before mismatch")
    try expect(object["before_truncated"] as? Bool == true, "before_truncated mismatch")
    try expect(object["after"] as? String == "後の文", "after mismatch")
    try expect(object["after_truncated"] as? Bool == false, "after_truncated mismatch")

}

try run("request settings suppress cached context and screen terms on both paths") {
    let cached = TyperetEditingContext(appName: "Editor", screenTerms: ["PrivateTerm"])
    for enabled in [true, false] {
        let client = TyperetFTClient(configuration: TyperetFTConfiguration(contextEnabled: enabled))
        for request in [
            try client.makeURLRequest(rawInput: "test", editingContext: cached),
            try client.makePrewarmURLRequest(editingContext: cached)
        ] {
            let body = try JSONSerialization.jsonObject(with: try require(request.httpBody, "body")) as? [String: Any]
            let context = body?["editing_context"] as? [String: Any]
            try expect((context != nil) == enabled, "context must honor current settings")
            try expect(context?["screen_terms"] == nil, "disabled screen terms must stay local")
        }
    }
}

try run("wire context follows the gateway's 80-scalar limits") {
    let text = String(repeating: "あ", count: 80)
    let context = TyperetEditingContext(
        appContext: TyperetAppContext(windowTitle: text + "extra"),
        before: "extra" + text, after: text + "extra"
    )
    let obj = try require(context.ftServerJSONObject(), "missing bounded context")
    for key in ["before", "after", "window_title"] {
        try expect(obj[key] as? String == text, "unexpected value for \(key)")
    }
    try expect(obj["before_truncated"] as? Bool == true && obj["after_truncated"] as? Bool == true, "flags")
}

try run("editing context preserves whitespace and omits empty context") {
    let context = TyperetEditingContext(appName: "App", hasCursorContext: true, before: "   ", after: "\n")
    let object = try require(context.ftServerJSONObject(), "context with app name should still exist")
    try expect(object["before"] as? String == "   ", "before whitespace should be preserved if present")
    try expect(TyperetEditingContext().ftServerJSONObject() == nil, "empty context should be omitted")
}

try run("app context detects secure text input roles") {
    try expect(
        TyperetAppContext.isSecureTextInput(role: "AXSecureTextField", subrole: nil),
        "secure text field role should be secure"
    )
    try expect(
        !TyperetAppContext.isSecureTextInput(role: "AXTextArea", subrole: nil),
        "text area should not be secure"
    )
}

try run("typeret FT configuration defaults load validate and save") {
    let defaultConfig = TyperetFTConfiguration()
    try expect(
        defaultConfig.effectiveBaseURL.absoluteString == "https://api.typeret.app/v1",
        "cloud effectiveBaseURL mismatch"
    )
    try expect(defaultConfig.contextEnabled, "context should default to enabled")

    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-config-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let configURL = directory.appendingPathComponent("config.json")

    let loadedDefault = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(loadedDefault == TyperetFTConfiguration(), "missing config should use defaults")

    let saved = TyperetFTConfiguration(
        contextEnabled: false
    )
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
    try saved.save(configURL: configURL)
    let dirAttrs = try FileManager.default.attributesOfItem(atPath: directory.path)
    let dirPerms = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
    try expect(dirPerms == 0o700, "config directory must be 0700 even when pre-existing, got \(String(describing: dirPerms))")
    let fileAttrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
    let filePerms = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue
    try expect(filePerms == 0o600, "config.json must be 0600, got \(String(describing: filePerms))")
    let loaded = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(loaded == saved, "saved configuration should round-trip")

    let savedObj = try require(
        JSONSerialization.jsonObject(with: try Data(contentsOf: configURL)) as? [String: Any],
        "saved config.json must be an object"
    )
    try expect(savedObj["base_url"] == nil, "base_url must not be persisted")
    try expect(savedObj["api_key"] == nil, "api_key must not be persisted")

    // Legacy config files containing base_url / api_key must load cleanly without error.
    try Data(#"{"schema_version":1,"mode":"server","base_url":"https://dev.typeret.app/v1","api_key":"legacy","context":{"enabled":false}}"#.utf8)
        .write(to: configURL)
    let loadedLegacy = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(loadedLegacy == saved, "legacy base_url/api_key keys must be ignored cleanly")
}

try run("typeret FT request carries raw input and editing context") {
    let client = TyperetFTClient(
        configuration: TyperetFTConfiguration()
    )
    let context = TyperetEditingContext(
        appName: "Zed",
        hasCursorContext: true,
        before: "前",
        after: "後"
    )
    let request = try client.makeURLRequest(rawInput: "APIwotsukau", editingContext: context)
    try expect(request.url?.absoluteString == "https://api.typeret.app/v1/convert", "convert URL mismatch")
    try expect(request.httpMethod == "POST", "method mismatch")
    try expect(request.timeoutInterval == 15, "cloud convert timeout should be 15s")
    try expect(request.value(forHTTPHeaderField: "Authorization") == nil, "authorization header must be absent")
    try expect(
        request.value(forHTTPHeaderField: "X-Typeret-Session") == TyperetFTClient.sessionID,
        "cloud request must include X-Typeret-Session sticky header"
    )
    try expect(!request.assumesHTTP3Capable, "Fly.io HTTP/2 endpoint must not force assumesHTTP3Capable")
    let body = try require(
        JSONSerialization.jsonObject(with: try require(request.httpBody, "missing body")) as? [String: Any],
        "request body must be a JSON object"
    )
    try expect(body["raw_input"] as? String == "APIwotsukau", "raw_input mismatch")
    try expect(body["model"] == nil, "model should not be sent by the client")
    let contextObject = try require(body["editing_context"] as? [String: Any], "editing_context missing")
    try expect(contextObject["app_name"] as? String == "Zed", "app_name mismatch")
    try expect(contextObject["before"] as? String == "前", "before mismatch")

    let noContextRequest = try client.makeURLRequest(rawInput: "test")
    let noContextBody = try require(
        JSONSerialization.jsonObject(with: try require(noContextRequest.httpBody, "missing body")) as? [String: Any],
        "request body must be a JSON object"
    )
    try expect(noContextBody["editing_context"] == nil, "empty context should be omitted")

    let cloudPrewarm = try client.makePrewarmURLRequest(editingContext: context)
    try expect(cloudPrewarm.url?.absoluteString == "https://api.typeret.app/v1/prewarm", "prewarm URL mismatch")
    try expect(
        cloudPrewarm.value(forHTTPHeaderField: "X-Typeret-Session") == TyperetFTClient.sessionID,
        "cloud prewarm must include matching X-Typeret-Session sticky header"
    )
    try expect(!cloudPrewarm.assumesHTTP3Capable, "Fly.io prewarm must not force assumesHTTP3Capable")
}

try run("typeret FT response parsing accepts text and candidate fallback") {
    let textResult = try TyperetFTClient.parseConversionResult(
        from: Data("{\"text\":\"  変換結果 \",\"candidates\":[\"候補\"]}".utf8)
    )
    try expect(textResult == "変換結果", "text should be trimmed and preferred")
    let candidateResult = try TyperetFTClient.parseConversionResult(
        from: Data("{\"candidates\":[\"  \",\"候補\"]}".utf8)
    )
    try expect(candidateResult == "候補", "first non-empty candidate should be used")
    do {
        _ = try TyperetFTClient.parseConversionResult(from: Data("{\"text\":\"   \",\"candidates\":[]}".utf8))
        throw TestFailure(message: "expected empty response to fail")
    } catch TyperetFTError.invalidResponse {}
}

try await runAsync("typeret FT client converts over URLSession") {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [TestURLProtocol.self]
    let session = URLSession(configuration: config)
    let client = TyperetFTClient(
        configuration: TyperetFTConfiguration(),
        session: session
    )

    TestURLProtocol.setHandler { request in
        guard let url = request.url else {
            throw URLError(.badURL)
        }
        guard url.path.hasSuffix("/convert") else {
            throw URLError(.unsupportedURL)
        }
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        let data = Data("{\"text\":\"変換結果\",\"candidates\":[\"変換結果\",\"別候補\"]}".utf8)
        return (response, data)
    }
    defer { TestURLProtocol.setHandler(nil) }

    let converted = try await client.convert(
        rawInput: "hennkann",
        editingContext: TyperetEditingContext(appName: "App", before: "context")
    )
    try expect(converted == "変換結果", "converted text mismatch")

    TestURLProtocol.setHandler { request in
        let url = request.url!
        let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
        return (response, Data("{\"error\":\"boom\"}".utf8))
    }
    do {
        _ = try await client.convert(rawInput: "error")
        throw TestFailure(message: "expected HTTP failure")
    } catch TyperetFTError.httpStatus(500, _, _) {}

    TestURLProtocol.setHandler { request in
        let url = request.url!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "12"]
        )!
        return (response, Data("{\"error\":\"rate limit\"}".utf8))
    }
    do {
        _ = try await client.convert(rawInput: "rate-limit")
        throw TestFailure(message: "expected 429 failure")
    } catch TyperetFTError.httpStatus(429, _, let retryAfter) {
        try expect(retryAfter == 12, "Retry-After header should be parsed into seconds")
    }
    TestURLProtocol.setHandler(nil)
}

try run("typeret FT configuration ignores legacy local and prewarm keys and saves cloud-only schema") {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-cloud-config-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let configURL = directory.appendingPathComponent("config.json")

    let legacyJSON = """
    {
      "schema_version": 1,
      "mode": "local_mlx",
      "local_mlx": {"port": 18123, "stage2_mode": "off"},
      "context": {"enabled": false},
      "prewarm": {"enabled": false},
      "auto_chunk": {"enabled": true},
      "auto_dictionary": {"enabled": false}
    }
    """
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(legacyJSON.utf8).write(to: configURL)

    let loaded = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(loaded.effectiveBaseURL == TyperetFTConfiguration.cloudBaseURL, "effectiveBaseURL must always be cloud")
    try expect(!loaded.contextEnabled, "contextEnabled should load from config.json")
    try expect(loaded.autoChunkEnabled, "autoChunkEnabled should load from config.json")
    try expect(!loaded.autoDictionaryEnabled, "autoDictionaryEnabled should load from config.json")

    try loaded.save(configURL: configURL)
    let savedObject = try require(
        JSONSerialization.jsonObject(with: try Data(contentsOf: configURL)) as? [String: Any],
        "saved config must be a JSON object"
    )
    try expect(savedObject["mode"] == nil, "saved config must not contain mode")
    try expect(savedObject["local_mlx"] == nil, "saved config must not contain local_mlx")
    try expect(savedObject["prewarm"] == nil, "saved config must not contain prewarm")
}

try await runAsync("typeret FT client prewarm handles 200, 204, 404, and 500") {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [TestURLProtocol.self]
    let session = URLSession(configuration: config)
    let client = TyperetFTClient(
        configuration: TyperetFTConfiguration(),
        session: session
    )
    let context = TyperetEditingContext(appName: "Slack", hasCursorContext: true, before: "お疲れ様です。")

    let req = try client.makePrewarmURLRequest(editingContext: context)
    try expect(req.url?.absoluteString == "https://api.typeret.app/v1/prewarm", "prewarm URL mismatch")
    try expect(req.httpMethod == "POST", "prewarm method mismatch")
    let reqBody = try require(
        JSONSerialization.jsonObject(with: try require(req.httpBody, "missing prewarm body")) as? [String: Any],
        "prewarm body must be JSON object"
    )
    let ctxObj = try require(reqBody["editing_context"] as? [String: Any], "editing_context missing")
    try expect(ctxObj["app_name"] as? String == "Slack", "prewarm app_name mismatch")
    try expect(reqBody["force"] == nil, "force must be omitted by default")

    let forceReq = try client.makePrewarmURLRequest(editingContext: nil, force: true)
    let forceBody = try require(
        JSONSerialization.jsonObject(with: try require(forceReq.httpBody, "missing force prewarm body")) as? [String: Any],
        "force prewarm body must be JSON object"
    )
    try expect(forceBody["force"] as? Bool == true, "force flag must be encoded when true")
    try expect(forceBody["editing_context"] == nil, "nil context must omit editing_context on force prewarm")

    defer { TestURLProtocol.setHandler(nil) }

    TestURLProtocol.setHandler { request in
        guard let url = request.url, url.path.hasSuffix("/prewarm") else {
            throw URLError(.unsupportedURL)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (response, Data("{\"cached_tokens\":229}".utf8))
    }
    let warmed = try await client.prewarm(editingContext: context)
    try expect(warmed == .warmed(cachedTokens: 229), "200 prewarm mismatch")

    TestURLProtocol.setHandler { request in
        let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!
        return (response, Data())
    }
    let skipped = try await client.prewarm(editingContext: context)
    try expect(skipped == .skipped, "204 prewarm should report skipped")

    TestURLProtocol.setHandler { request in
        let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
        return (response, Data("{\"error\":\"not found\"}".utf8))
    }
    let unsupported = try await client.prewarm(editingContext: context)
    try expect(unsupported == .unsupported, "404 prewarm should report unsupported")

    TestURLProtocol.setHandler { request in
        let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
        return (response, Data("{\"error\":\"boom\"}".utf8))
    }
    do {
        _ = try await client.prewarm(editingContext: context)
        throw TestFailure(message: "expected 500 prewarm to throw")
    } catch TyperetFTError.httpStatus(500, _, _) {}
}

try run("prewarm coordinator gates context-only cloud mode, idle wakeup force prewarm, and backoff") {
    var coord = TyperetPrewarmCoordinator(
        minRawLength: 3,
        contextDedupeTTL: 30,
        idleWakeupInterval: 15,
        unsupportedBackoff: 60
    )
    let ctx1 = TyperetEditingContext(appName: "Slack", hasCursorContext: true, before: "昨日の件ですが、")
    let ctx2 = TyperetEditingContext(appName: "Zed", hasCursorContext: true, before: "func main()")
    let t0 = Date(timeIntervalSince1970: 1_000)

    // Cold/initial server state triggers idle wake-up on the 1st char with force=true even without context.
    try expect(coord.isIdleWakeup(now: t0), "initial state without server activity should be idle wakeup")
    let coldTrigger = try require(
        coord.shouldTrigger(compositionID: "c0", rawInput: "o", editingContext: nil, now: t0),
        "cold idle wakeup should fire on first character even with nil context"
    )
    try expect(coldTrigger.force, "cold idle wakeup must set force=true")
    try expect(coldTrigger.fingerprint.isEmpty, "nil context wakeup should carry empty fingerprint")
    try expect(
        coord.shouldTrigger(compositionID: "c0", rawInput: "otu", editingContext: ctx1, now: t0.addingTimeInterval(0.5)) == nil,
        "cloud mode must trigger at most once per composition after idle wakeup"
    )
    coord.recordSuccess(fingerprint: coldTrigger.fingerprint, now: t0.addingTimeInterval(0.1))
    try expect(!coord.isIdleWakeup(now: t0.addingTimeInterval(1)), "recent server activity should clear idle wakeup")

    // Active (non-idle) cloud mode: context-only prewarm once per composition with TTL dedupe.
    try expect(
        coord.shouldTrigger(compositionID: "c1", rawInput: "ot", editingContext: ctx1, now: t0.addingTimeInterval(1)) == nil,
        "below minRawLength must not trigger when not idle"
    )
    try expect(
        coord.shouldTrigger(compositionID: "c1", rawInput: "otu", editingContext: TyperetEditingContext(), now: t0.addingTimeInterval(1)) == nil,
        "empty editing context must not trigger in active cloud mode"
    )
    let tr1 = try require(
        coord.shouldTrigger(compositionID: "c1", rawInput: "otu", editingContext: ctx1, now: t0.addingTimeInterval(1)),
        "first active trigger at minRawLength should fire"
    )
    try expect(!tr1.force, "active context prewarm must not set force=true")
    try expect(
        coord.shouldTrigger(compositionID: "c1", rawInput: "otuk", editingContext: ctx1, now: t0.addingTimeInterval(2)) == nil,
        "cloud mode must trigger at most once per composition"
    )
    coord.recordSuccess(fingerprint: tr1.fingerprint, now: t0.addingTimeInterval(1.2))
    try expect(
        coord.shouldTrigger(compositionID: "c2", rawInput: "otu", editingContext: ctx1, now: t0.addingTimeInterval(5)) == nil,
        "identical context within TTL and idle interval must deduplicate"
    )
    let tr2 = try require(
        coord.shouldTrigger(compositionID: "c3", rawInput: "otu", editingContext: ctx2, now: t0.addingTimeInterval(5)),
        "different context must trigger immediately"
    )
    try expect(!tr2.force, "different context while active must not set force=true")
    coord.recordServerActivity(now: t0.addingTimeInterval(5.2))

    // Idle wakeup after >=15s inactivity bypasses identical-context 30s TTL and fires on 1st char with force=true.
    let idleTrigger = try require(
        coord.shouldTrigger(compositionID: "c4", rawInput: "a", editingContext: ctx1, now: t0.addingTimeInterval(21)),
        "idle wakeup after idleWakeupInterval must bypass context dedupe TTL and fire on 1st char"
    )
    try expect(idleTrigger.force, "idle wakeup trigger must set force=true")
    try expect(idleTrigger.fingerprint == tr1.fingerprint, "idle wakeup with context should carry context fingerprint")
    coord.recordServerActivity(now: t0.addingTimeInterval(21.1))

    // Conversion activity refreshes idle timer so subsequent short compositions stay non-idle.
    try expect(
        coord.shouldTrigger(compositionID: "c5", rawInput: "a", editingContext: nil, now: t0.addingTimeInterval(30)) == nil,
        "within idleWakeupInterval of server activity must not trigger idle wakeup"
    )
    coord.recordUnsupported(now: t0.addingTimeInterval(30))
    try expect(
        coord.shouldTrigger(compositionID: "c6", rawInput: "a", editingContext: ctx1, now: t0.addingTimeInterval(50)) == nil,
        "unsupported backoff must suppress idle wakeup too"
    )
    try expect(
        coord.shouldTrigger(compositionID: "c7", rawInput: "a", editingContext: ctx1, now: t0.addingTimeInterval(95)) != nil,
        "trigger must resume after unsupported backoff"
    )
    coord.recordUnsupported(now: t0.addingTimeInterval(100))
    coord.reset()
    try expect(
        coord.shouldTrigger(compositionID: "c8", rawInput: "a", editingContext: ctx1, now: t0.addingTimeInterval(101)) != nil,
        "reset must clear unsupported backoff"
    )
}

try run("text previews truncate without losing original length") {
    let preview = TyperetLogTextPreview.make("abcdefghij", limit: 4)
    try expect(preview.preview == "abcd", "preview mismatch")
    try expect(preview.length == 10, "length mismatch")
    try expect(preview.truncated, "truncation flag mismatch")
    try expectJSONEqual(preview.jsonObject, [
        "preview": "abcd",
        "len": 10,
        "truncated": true
    ], "preview JSON mismatch")

    let defaults = TyperetLoggingSettings()
    try expect(defaults.previewCharacters == 120, "default preview limit should stay 120")
    try expect(defaults.conversionPreviewCharacters == 1024, "conversion preview limit should default to 1024")
    let mediumConversion = String(repeating: "a", count: 300)
    let mediumPreview = TyperetLogTextPreview.make(
        mediumConversion,
        limit: defaults.conversionPreviewCharacters
    )
    try expect(!mediumPreview.truncated && mediumPreview.preview == mediumConversion, "300-char conversion should not truncate")
    let longConversion = String(repeating: "b", count: 1200)
    let longPreview = TyperetLogTextPreview.make(
        longConversion,
        limit: defaults.conversionPreviewCharacters
    )
    try expect(longPreview.truncated && longPreview.preview.count == 1024 && longPreview.length == 1200, "1200-char conversion should truncate at 1024")
}

try run("event logger writes one JSON object per line") {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-logger-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let logURL = directory.appendingPathComponent("events.jsonl")
    let logger = TyperetEventLogger(
        logURL: logURL,
        settings: TyperetLoggingSettings(level: .debug, maxBytes: 1_024, retentionDays: 1)
    )
    logger.log(
        level: .info,
        event: "test.event",
        component: "test",
        sessionID: "session",
        data: ["value": 1]
    )
    logger.log(
        level: .debug,
        event: "test.debug",
        component: "test",
        sessionID: "session",
        data: ["value": 2]
    )
    logger.flush()
    let lines = try String(contentsOf: logURL, encoding: .utf8).split(separator: "\n")
    try expect(lines.count == 2, "expected two log lines")
    let first = try require(
        JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any],
        "log line must be a JSON object"
    )
    try expect(first["event"] as? String == "test.event", "event mismatch")
    try expect(first["session_id"] as? String == "session", "session mismatch")
    try expect(logger.persistsToDisk, "file logger must report persistsToDisk == true")
}

try run("in-memory event logger keeps bounded ring buffer without creating files") {
    let logger = TyperetEventLogger(
        destination: .inMemory(maxEntries: 2),
        settings: TyperetLoggingSettings(level: .info)
    )
    try expect(!logger.persistsToDisk, "in-memory logger must report persistsToDisk == false")
    logger.log(
        level: .debug,
        event: "ignored.debug",
        component: "test",
        sessionID: "session",
        data: ["idx": 0]
    )
    logger.log(
        level: .info,
        event: "first.info",
        component: "test",
        sessionID: "session",
        data: ["idx": 1]
    )
    logger.log(
        level: .info,
        event: "second.info",
        component: "test",
        sessionID: "session",
        data: ["idx": 2]
    )
    logger.log(
        level: .error,
        event: "third.error",
        component: "test",
        sessionID: "session",
        data: ["idx": 3]
    )
    logger.flush()
    let lines = logger.recentLines()
    try expect(lines.count == 2, "in-memory ring buffer must evict oldest entries past maxEntries")
    let decoded = try lines.map { line in
        try require(
            JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
            "in-memory log line must be valid JSON"
        )
    }
    try expect(decoded[0]["event"] as? String == "second.info", "oldest retained entry mismatch")
    try expect(decoded[1]["event"] as? String == "third.error", "newest retained entry mismatch")
}

try run("user dictionary normalizes and validates kana and ascii readings matching Rust gateway") {
    let kana = try TyperetUserDictionary.normalize(reading: "カジヒロ", surface: "梶廣")
    try expect(kana.reading == "かじひろ", "katakana reading should normalize to hiragana")
    try expect(kana.surface == "梶廣", "surface mismatch")

    let vu = try TyperetUserDictionary.normalize(reading: "ヴぁいー", surface: "Vai")
    try expect(vu.reading == "ゔぁいー", "vu + small kana + prolonged sound mark must be preserved")

    let ascii = try TyperetUserDictionary.normalize(reading: "NODE.JS", surface: "Node.js")
    try expect(ascii.reading == "node.js", "ASCII reading should lowercase")

    let symbols = try TyperetUserDictionary.normalize(reading: "C++_#1-A", surface: "C++ #1")
    try expect(symbols.reading == "c++_#1-a", "ASCII symbols - . _ + # must be allowed")

    let surfaceWithEquals = try TyperetUserDictionary.normalize(reading: "x", surface: "a=b")
    try expect(surfaceWithEquals.surface == "a=b", "surface may contain =")

    for (reading, surface) in [
        ("かなabc", "x"),
        ("a b", "x"),
        ("a\tb", "x"),
        ("a\nb", "x"),
        ("a=b", "x"),
        ("", "x"),
        ("abc", ""),
        ("abc", "   "),
        ("abc", "line1\nline2"),
        ("abc", "line1\rline2"),
        ("かな　かな", "x")
    ] {
        do {
            _ = try TyperetUserDictionary.normalize(reading: reading, surface: surface)
            throw TestFailure(message: "expected invalid entry to fail: \(reading) / \(surface)")
        } catch let err as TyperetUserDictionaryError {
            let desc = err.localizedDescription
            try expect(!desc.contains(reading) || reading.isEmpty, "error must not leak reading")
            try expect(!desc.contains(surface) || surface.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "error must not leak surface")
        }
    }
}

try run("user dictionary persists with 0600 permissions, reloads on mtime change, and imports TSV") {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-dict-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let dictURL = directory.appendingPathComponent("dictionary.json")

    let store = TyperetUserDictionaryStore(dictionaryURL: dictURL)
    try expect(store.currentDictionary().entries.isEmpty, "missing dictionary should start empty")

    var dict = TyperetUserDictionary()
    let e1 = try dict.addEntry(reading: "Typeret", surface: "typeret", enabled: true)
    let e2 = try dict.addEntry(reading: "カジヒロ", surface: "梶廣", enabled: false)
    try store.save(dict)

    let attrs = try FileManager.default.attributesOfItem(atPath: dictURL.path)
    let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
    try expect(perms == 0o600, "dictionary.json must have 0600 permissions, got \(String(describing: perms))")

    let rawObj = try require(
        JSONSerialization.jsonObject(with: try Data(contentsOf: dictURL)) as? [String: Any],
        "dictionary.json must be JSON object"
    )
    try expect(rawObj["schema_version"] as? Int == 1, "schema_version must be 1")
    let rawEntries = try require(rawObj["entries"] as? [[String: Any]], "entries must be array")
    try expect(rawEntries.count == 2, "expected 2 persisted entries")
    try expect(store.enabledEntries() == [e1], "enabledEntries must exclude disabled entries")

    // External edit to dictionary.json must be reflected immediately on next read.
    var external = dict
    _ = external.setEnabled(id: e2.id, enabled: true)
    _ = try external.addEntry(reading: "azookey", surface: "azooKey", enabled: true)
    try external.save(dictionaryURL: dictURL)
    let reloaded = store.currentDictionary()
    try expect(reloaded.entries.count == 3, "external edit must reload automatically")
    try expect(reloaded.enabledEntries.count == 3, "re-enabled entry must appear")

    // TSV import handles BOM, CRLF, extra columns, normalization, duplicates, and invalid lines.
    let tsv = "\u{FEFF}YouTube\tYouTube\r\n"
        + "ウィフィ\tWi-Fi\t名詞\r\n"
        + "typeret\ttyperet\r\n"
        + "bad=key\tInvalid\r\n"
        + "missing_tab_only\r\n"
        + "\r\n"
        + "#\tハッシュ\r\n"
    var importDict = reloaded
    let importResult = importDict.importTSV(tsv)
    try expect(importResult.addedCount == 3, "expected 3 added TSV rows, got \(importResult.addedCount)")
    try expect(importResult.duplicateCount == 1, "expected 1 duplicate TSV row, got \(importResult.duplicateCount)")
    try expect(importResult.skippedInvalidCount == 2, "expected 2 invalid TSV rows, got \(importResult.skippedInvalidCount)")
    try expect(
        importDict.entries.contains(where: { $0.reading == "うぃふぃ" && $0.surface == "Wi-Fi" }),
        "TSV katakana reading should normalize to hiragana"
    )
    try expect(
        importDict.entries.contains(where: { $0.reading == "#" && $0.surface == "ハッシュ" }),
        "TSV # reading must not be treated as comment"
    )

    // Update and remove operations.
    _ = try importDict.updateEntry(id: e1.id, reading: "たいぷれっと", surface: "typeret", enabled: true)
    try expect(
        importDict.entries.first(where: { $0.id == e1.id })?.reading == "たいぷれっと",
        "updateEntry must update normalized reading"
    )
    try expect(importDict.removeEntry(id: e2.id), "removeEntry should remove existing entry")
    try expect(!importDict.entries.contains(where: { $0.id == e2.id }), "removed entry must be gone")
}

private func cloudSurfaces(_ raw: String, _ entries: [TyperetUserDictionaryEntry]) throws -> [String] {
    let client = TyperetFTClient(configuration: TyperetFTConfiguration())
    let request = try client.makeURLRequest(rawInput: raw, userDictionary: entries)
    let body = try JSONSerialization.jsonObject(with: try require(request.httpBody, "body")) as? [String: Any]
    guard let payload = body?["user_dictionary"] else { return [] }
    let rows = try require(payload as? [[String: String]], "invalid dictionary payload")
    try expect(!rows.isEmpty, "omit the key when nothing matches")
    return rows.compactMap { $0["surface"] }
}

try run("cloud dictionary follows gateway nasal, particle, code and English boundaries") {
    let cases: [(String, String, Bool)] = [
        ("rennai", "れんあい", true), ("rennai", "れんない", false),
        ("tenninn", "てんいん", true), ("shinnyuu", "しんゆう", true),
        ("akichan", "あき", true), ("koushinnshita", "こうし", false),
        ("koushou", "こうし", false), ("saizikkouzi", "こうじ", false),
        ("akizora", "あき", false), ("a", "あ", true), ("ai", "あ", false),
        ("Pythonnikaku", "python", true), ("jsonnokey", "json", true),
        ("emacsde", "mac", false), ("macno", "mac", true), ("kidoumachi", "mac", false),
        ("javascript", "java", false), ("kaigi", "ai", false), ("gitde", "git", true),
        ("en", "en", true), ("ennpitsu", "en", false), ("cat", "a", false),
        ("githubdekajihiro", "かじひろ", true), ("githubdekaku", "でか", false),
        ("kajihiro.swift", "かじひろ", false), ("https://host/kajihiro", "かじひろ", false),
        ("https://host/dekajihiro", "かじひろ", true), ("kajihiroX", "かじひろ", false),
        ("kajihiroAPI", "かじひろ", true), ("C++de", "c++", true)
    ]
    for (raw, reading, expected) in cases {
        let result = try cloudSurfaces(raw, [.init(reading: reading, surface: "word")])
        try expect(result == (expected ? ["word"] : []), "unexpected cloud match for \(raw) / \(reading)")
    }
}

try run("cloud dictionary keeps long readings first, stable groups and token-budget alternatives") {
    var entries: [TyperetUserDictionaryEntry] = [
        .init(reading: "git", surface: "Git"),
        .init(reading: "mac", surface: "Mac"),
        .init(reading: "git", surface: "GIT"),
        .init(reading: "git", surface: "Git"),
        .init(reading: "python", surface: "Python")
    ]
    let ordered = try cloudSurfaces("git Mac python", entries)
    try expect(ordered == ["Python", "Git", "GIT", "Mac"], "unexpected priority or duplicate")
    entries = (0..<300).map { .init(reading: "git", surface: "word\($0)") }
    let result = try cloudSurfaces("git", entries)
    try expect(result.count == TyperetFTClient.maxDictionaryPayloadEntries, "entry limit")
}

try await runAsync("typeret FT client includes enabled user_dictionary in convert") {
    let entries = [
        try TyperetUserDictionary.makeEntry(reading: "たいぷれっと", surface: "typeret", enabled: true),
        try TyperetUserDictionary.makeEntry(reading: "azookey", surface: "azooKey", enabled: true),
        try TyperetUserDictionary.makeEntry(reading: "じしょ", surface: "DisabledEntry", enabled: false)
    ]
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [TestURLProtocol.self]
    let session = URLSession(configuration: config)
    let client = TyperetFTClient(
        configuration: TyperetFTConfiguration(),
        session: session
    )

    let convertReq = try client.makeURLRequest(
        rawInput: "taipurettonojisho",
        editingContext: nil,
        userDictionary: entries
    )
    let convertBody = try require(
        JSONSerialization.jsonObject(with: try require(convertReq.httpBody, "missing convert body")) as? [String: Any],
        "convert body must be JSON object"
    )
    let convertDict = try require(convertBody["user_dictionary"] as? [[String: Any]], "convert user_dictionary missing")
    try expect(convertDict.count == 1, "disabled and unrelated entries must be omitted")
    try expect(convertDict[0]["reading"] as? String == "たいぷれっと", "convert reading mismatch")
    try expect(convertDict[0]["surface"] as? String == "typeret", "convert surface mismatch")
    try expect(convertDict[0]["id"] == nil, "UUID should not be sent in API payload")

    // Empty or all-disabled dictionary must omit user_dictionary key.
    let emptyDictReq = try client.makeURLRequest(rawInput: "tesuto", userDictionary: [entries[2]])
    let emptyDictBody = try require(
        JSONSerialization.jsonObject(with: try require(emptyDictReq.httpBody, "missing body")) as? [String: Any],
        "body must be JSON object"
    )
    try expect(emptyDictBody["user_dictionary"] == nil, "disabled-only dictionary should omit user_dictionary")

    // Cloud prewarm omits user_dictionary.
    let cloudContextOnlyPrewarm = try client.makePrewarmURLRequest(
        editingContext: TyperetEditingContext(appName: "Zed")
    )
    let cloudPrewarmBody = try require(
        JSONSerialization.jsonObject(with: try require(cloudContextOnlyPrewarm.httpBody, "missing cloud prewarm body")) as? [String: Any],
        "cloud prewarm body must be JSON object"
    )
    try expect(cloudPrewarmBody["user_dictionary"] == nil, "context-only prewarm must omit unused user_dictionary")

    // Large (700-entry) TSV-scale dictionary stays bounded (<=256 entries, <32 KB) while prioritizing late matching entries.
    var largeEntries: [TyperetUserDictionaryEntry] = []
    for idx in 0..<699 {
        largeEntries.append(
            try TyperetUserDictionary.makeEntry(
                reading: "damiiword\(idx)",
                surface: "ダミー登録単語_\(idx)_サンプル表記",
                enabled: true
            )
        )
    }
    let tailMatch = try TyperetUserDictionary.makeEntry(
        reading: "たいぷれっと",
        surface: "typeret",
        enabled: true
    )
    largeEntries.append(tailMatch)
    let largeReq = try client.makeURLRequest(
        rawInput: "taipurettonokenshou",
        editingContext: TyperetEditingContext(appName: "Zed", hasCursorContext: true, before: "前の文脈"),
        userDictionary: largeEntries
    )
    let largeRawBody = try require(largeReq.httpBody, "missing large convert body")
    try expect(largeRawBody.count < 32 * 1024, "large dictionary request body (\(largeRawBody.count) B) must fit under 32 KB")
    let largeBody = try require(
        JSONSerialization.jsonObject(with: largeRawBody) as? [String: Any],
        "large body must be JSON object"
    )
    let largeDict = try require(largeBody["user_dictionary"] as? [[String: Any]], "large user_dictionary missing")
    try expect(largeDict.count == 1, "unmatched entries must never fill spare payload space")
    try expect(largeDict.first?["reading"] as? String == "たいぷれっと", "tail matching entry must be prioritized first")
}


private func appendUInt16LE(_ value: Int, to data: inout Data) {
    data.append(UInt8(value & 0xFF))
    data.append(UInt8((value >> 8) & 0xFF))
}

private func appendUInt32LE(_ value: Int, to data: inout Data) {
    data.append(UInt8(value & 0xFF))
    data.append(UInt8((value >> 8) & 0xFF))
    data.append(UInt8((value >> 16) & 0xFF))
    data.append(UInt8((value >> 24) & 0xFF))
}

private func appendUInt64LE(_ value: UInt64, to data: inout Data) {
    for shift in 0..<8 {
        data.append(UInt8((value >> UInt64(shift * 8)) & 0xFF))
    }
}

private func makeStaticDictionaryFixture(
    _ entries: [(String, [String])]
) throws -> (dictionary: TyperetStaticDictionary, directory: URL) {
    let sorted = entries.sorted {
        Array($0.0.utf8).lexicographicallyPrecedes(Array($1.0.utf8))
    }
    var records = Data()
    var offsets: [Int] = []
    for (reading, candidates) in sorted {
        offsets.append(records.count)
        let keyBytes = Array(reading.utf8)
        appendUInt16LE(keyBytes.count, to: &records)
        records.append(contentsOf: keyBytes)
        records.append(UInt8(candidates.count))
        for candidate in candidates {
            let surfaceBytes = Array(candidate.utf8)
            appendUInt16LE(surfaceBytes.count, to: &records)
            records.append(contentsOf: surfaceBytes)
        }
    }
    var payload = Data()
    payload.append(contentsOf: Array("TRDICT01".utf8))
    appendUInt32LE(1, to: &payload)
    appendUInt32LE(sorted.count, to: &payload)
    appendUInt64LE(32, to: &payload)
    appendUInt64LE(UInt64(32 + sorted.count * 4), to: &payload)
    for offset in offsets {
        appendUInt32LE(offset, to: &payload)
    }
    payload.append(records)

    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-static-dict-fixture-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("dictionary.bin")
    try payload.write(to: url)
    return (try TyperetStaticDictionary(url: url), directory)
}

try run("romaji to hiragana covers standard syllables digraphs sokuon n and small kana") {
    let cases: [(String, String)] = [
        ("kanji", "かんじ"),
        ("kyou", "きょう"),
        ("kya", "きゃ"),
        ("sha", "しゃ"),
        ("cha", "ちゃ"),
        ("tsu", "つ"),
        ("chi", "ち"),
        ("fu", "ふ"),
        ("gakkou", "がっこう"),
        ("kitte", "きって"),
        ("issho", "いっしょ"),
        ("nn", "ん"),
        ("konnichiha", "こんにちは"),
        ("hon", "ほん"),
        ("kanji", "かんじ"),
        ("shinbun", "しんぶん"),
        ("la", "ぁ"),
        ("xa", "ぁ"),
        ("ltsu", "っ"),
        ("xtsu", "っ"),
        ("ko-hi-", "こーひー"),
        ("matcha", "まっちゃ"),
        ("wha", "うぁ"),
        ("whi", "うぃ"),
        ("whe", "うぇ"),
        ("who", "うぉ"),
        ("dha", "でゃ"),
        ("dhu", "でゅ"),
        ("dho", "でょ"),
        ("tha", "てゃ"),
        ("thu", "てゅ"),
        ("tho", "てょ"),
        ("fya", "ふゃ"),
        ("fyu", "ふゅ"),
        ("fyo", "ふょ"),
        ("tyekku", "ちぇっく"),
        ("syeruta-", "しぇるたー"),
        ("zyetto", "じぇっと"),
        ("tatwu-", "たとぅー"),
        ("dwu-", "どぅー"),
        ("API123", "あぴ123"),
        ("a!", "あ!")
    ]
    for (input, expected) in cases {
        try expect(
            TyperetRomajiKana.romajiToHiragana(input) == expected,
            "romaji \(input) -> \(TyperetRomajiKana.romajiToHiragana(input)), expected \(expected)"
        )
    }
    try expect(TyperetRomajiKana.hiraganaToKatakana("ひらがなー") == "ヒラガナー", "katakana conversion mismatch")
    try expect(TyperetRomajiKana.romajiToKatakana("ko-hi-") == "コーヒー", "romaji to katakana mismatch")
    try expect(TyperetRomajiKana.romajiToKatakana("tyekku") == "チェック", "tye katakana mismatch")
    try expect(TyperetRomajiKana.romajiToKatakana("syeruta-") == "シェルター", "sye katakana mismatch")
    try expect(TyperetRomajiKana.romajiToKatakana("tatwu-") == "タトゥー", "twu katakana mismatch")
    try expect(
        TyperetRomajiKana.katakanaToHalfwidthKatakana("アイウエオァィゥェォガギグゲゴパピプペポヴァヴィヴヴェヴォッャュョヮー")
            == "ｱｲｳｴｵｧｨｩｪｫｶﾞｷﾞｸﾞｹﾞｺﾞﾊﾟﾋﾟﾌﾟﾍﾟﾎﾟｳﾞｧｳﾞｨｳﾞｳﾞｪｳﾞｫｯｬｭｮﾜｰ",
        "half-width katakana conversion mismatch"
    )
    try expect(
        TyperetRomajiKana.romajiToHalfwidthKatakana("gakkou") == "ｶﾞｯｺｳ",
        "romaji to half-width katakana voiced/sokuon mismatch"
    )
    try expect(
        TyperetRomajiKana.romajiToHalfwidthKatakana("pasokon") == "ﾊﾟｿｺﾝ",
        "romaji to half-width katakana semi-voiced mismatch"
    )
    try expect(
        TyperetRomajiKana.romajiToHalfwidthKatakana("ko-hi-") == "ｺｰﾋｰ",
        "romaji to half-width katakana prolonged mark mismatch"
    )
    try expect(
        TyperetRomajiKana.romajiToHalfwidthKatakana("API123!") == "ｱﾋﾟ123!",
        "romaji to half-width katakana mixed ASCII mismatch"
    )
    try expect(
        TyperetRomajiKana.asciiToFullwidth("Abc 123!~") == "Ａｂｃ　１２３！～",
        "ascii to full-width conversion mismatch"
    )
    try expect(
        TyperetRomajiKana.fullwidthASCIIVariants("test") == ["ｔｅｓｔ", "ＴＥＳＴ", "Ｔｅｓｔ"],
        "fullwidth ASCII lowercase cycling mismatch"
    )
    try expect(
        TyperetRomajiKana.fullwidthASCIIVariants("API") == ["ＡＰＩ", "ａｐｉ", "Ａｐｉ"],
        "fullwidth ASCII uppercase cycling mismatch"
    )
    try expect(
        TyperetRomajiKana.fullwidthASCIIVariants("hello world")
            == ["ｈｅｌｌｏ　ｗｏｒｌｄ", "ＨＥＬＬＯ　ＷＯＲＬＤ", "Ｈｅｌｌｏ　Ｗｏｒｌｄ"],
        "fullwidth ASCII multi-word cycling mismatch"
    )
    try expect(
        TyperetRomajiKana.fullwidthASCIIVariants("123") == ["１２３"],
        "fullwidth ASCII digits should deduplicate"
    )
}

try run("static Mozc dictionary resource loads lazily and returns cost-ordered candidates") {
    let url = try require(TyperetStaticDictionary.defaultResourceURL(), "default static dictionary resource URL")
    let dictionary = try TyperetStaticDictionary(url: url)
    try expect(dictionary.readingCount > 50_000, "expected a compact but broad Mozc reading index")
    let kanji = dictionary.lookup("かんじ")
    try expect(kanji.first == "感じ", "cost-ordered top candidate mismatch: \(kanji)")
    try expect(kanji.contains("漢字"), "common homophone should be present")
    let singleKanji = dictionary.lookup("あ")
    try expect(singleKanji.contains("亜") || singleKanji.contains("化"), "single kanji candidates should be included")
    try expect(dictionary.lookup("zzzzzzzzzzzz").isEmpty, "missing reading should return empty")
}

try run("candidate generator prioritizes user dictionary, static top three, kana, remaining static, halfwidth katakana, fullwidth ASCII, raw ASCII") {
    let fixture = try makeStaticDictionaryFixture([
        ("かいて", ["買い手", "買手", "飼手"]),
        ("かい", ["かい", "書い", "描い", "海", "界"])
    ])
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let entries = [
        try TyperetUserDictionary.makeEntry(reading: "かいて", surface: "ユーザー1", enabled: true),
        try TyperetUserDictionary.makeEntry(reading: "KAITE", surface: "user-ascii", enabled: true),
        try TyperetUserDictionary.makeEntry(reading: "かいて", surface: "disabled", enabled: false)
    ]
    let candidates = TyperetCandidateGenerator(
        staticDictionary: fixture.dictionary
    ).generate(rawBuffer: "kaite", userDictionaryEntries: entries)
    let prefix = Array(candidates.prefix(7))
    try expect(
        prefix == ["ユーザー1", "user-ascii", "買い手", "買手", "飼手", "かいて", "カイテ"],
        "candidate order mismatch: \(prefix)"
    )
    try expect(candidates.contains("書いて"), "stem fallback candidate should be included: \(candidates)")
    try expect(!candidates.contains("disabled"), "disabled user dictionary entry must be excluded")
    try expect(
        Array(candidates.suffix(3)) == ["ｶｲﾃ", "ｋａｉｔｅ", "kaite"],
        "tail candidates should be half-width katakana, full-width ASCII, raw ASCII: \(candidates)"
    )
    try expect(Set(candidates).count == candidates.count, "candidates must be deduplicated")
    try expect(candidates.allSatisfy { !$0.isEmpty }, "empty candidates must be omitted")
}

try run("simple stem fallback only conjugates okurigana stems and never splits unknown words") {
    let fixture = try makeStaticDictionaryFixture([
        ("かい", ["かい", "書い", "描い", "海", "界"]),
        ("か", ["化", "過", "日"]),
        ("たい", ["対", "耐", "帯", "炊い"])
    ])
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let candidates = TyperetCandidateGenerator(
        staticDictionary: fixture.dictionary
    ).generate(rawBuffer: "kaite", userDictionaryEntries: [])
    try expect(candidates.contains("書いて"), "okurigana stem should produce 書いて: \(candidates)")
    try expect(!candidates.contains("海て"), "bare kanji nouns must not produce conjugated fallback: \(candidates)")
    try expect(!candidates.contains("化いて"), "single-character stem noise must not appear: \(candidates)")

    let unknownWord = TyperetCandidateGenerator(
        staticDictionary: fixture.dictionary
    ).generate(rawBuffer: "taipuretto", userDictionaryEntries: [])
    try expect(
        unknownWord == ["たいぷれっと", "タイプレット", "ﾀｲﾌﾟﾚｯﾄ", "ｔａｉｐｕｒｅｔｔｏ", "taipuretto"],
        "unknown words must not be split into unrelated prefix + suffix candidates: \(unknownWord)"
    )

    let digitsOnly = TyperetCandidateGenerator(
        staticDictionary: fixture.dictionary
    ).generate(rawBuffer: "123", userDictionaryEntries: [])
    try expect(
        digitsOnly == ["１２３", "123"],
        "digits-only input should offer full-width digits before raw ASCII: \(digitsOnly)"
    )
}

try run("candidate generator handles actual Mozc fallback and mixed non-Japanese input safely") {
    let url = try require(TyperetStaticDictionary.defaultResourceURL(), "default static dictionary resource URL")
    let dictionary = try TyperetStaticDictionary(url: url)
    let generator = TyperetCandidateGenerator(staticDictionary: dictionary)
    let kaite = generator.generate(rawBuffer: "kaite", userDictionaryEntries: [])
    try expect(kaite.contains("書いて"), "actual Mozc fallback should contain 書いて: \(kaite)")
    try expect(kaite.contains("かいて") && kaite.contains("カイテ"), "hiragana and katakana should be present")
    try expect(kaite.last == "kaite", "raw ASCII should be preserved")
    let tabeta = generator.generate(rawBuffer: "tabeta", userDictionaryEntries: [])
    try expect(tabeta.contains("食べた"), "actual Mozc fallback should contain 食べた: \(tabeta)")
    let nonde = generator.generate(rawBuffer: "nonde", userDictionaryEntries: [])
    try expect(nonde.contains("飲んで"), "actual Mozc fallback should contain 飲んで: \(nonde)")
    let yonda = generator.generate(rawBuffer: "yonda", userDictionaryEntries: [])
    try expect(yonda.contains("読んだ"), "actual Mozc fallback should contain 読んだ: \(yonda)")
    let shirabete = generator.generate(rawBuffer: "shirabete", userDictionaryEntries: [])
    try expect(shirabete.contains("調べて"), "actual Mozc fallback should contain 調べて: \(shirabete)")
    let takakatta = generator.generate(rawBuffer: "takakatta", userDictionaryEntries: [])
    try expect(takakatta.contains("高かった"), "actual Mozc fallback should contain 高かった: \(takakatta)")
    let taipuretto = generator.generate(rawBuffer: "taipuretto", userDictionaryEntries: [])
    try expect(
        taipuretto == ["たいぷれっと", "タイプレット", "ﾀｲﾌﾟﾚｯﾄ", "ｔａｉｐｕｒｅｔｔｏ", "taipuretto"],
        "unknown word taipuretto must not produce bogus noun-prefix splits: \(taipuretto)"
    )
    let mixed = generator.generate(rawBuffer: "feature flag!", userDictionaryEntries: [])
    try expect(mixed.contains("ｆｅａｔｕｒｅ　ｆｌａｇ！"), "mixed raw input should include full-width ASCII candidate")
    try expect(mixed.last == "feature flag!", "mixed raw input should be preserved as a candidate")
    try expect(!mixed.isEmpty && mixed.allSatisfy { !$0.isEmpty }, "mixed input should not crash or emit empty candidates")
}

try run("initial static candidates skip kana and user-dictionary duplicates before kana steps") {
    let fixture = try makeStaticDictionaryFixture([
        ("かいて", ["かいて", "買い手", "カイテ", "ｶｲﾃ", "ｋａｉｔｅ", "買手", "飼手", "kaite"])
    ])
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let userEntries = [
        try TyperetUserDictionary.makeEntry(reading: "かいて", surface: "買い手", enabled: true)
    ]
    let candidates = TyperetCandidateGenerator(
        staticDictionary: fixture.dictionary
    ).generate(rawBuffer: "kaite", userDictionaryEntries: userEntries)
    try expect(
        candidates == ["買い手", "買手", "飼手", "かいて", "カイテ", "ｶｲﾃ", "ｋａｉｔｅ", "kaite"],
        "early static slots must come from distinct kanji candidates before kana/width/raw: \(candidates)"
    )
}

try run("actual Mozc candidates place kanji ahead of hiragana and katakana readings") {
    let url = try require(TyperetStaticDictionary.defaultResourceURL(), "default static dictionary resource URL")
    let dictionary = try TyperetStaticDictionary(url: url)
    let generator = TyperetCandidateGenerator(staticDictionary: dictionary)

    let kanjiCandidates = generator.generate(rawBuffer: "kanji", userDictionaryEntries: [])
    let kanjiIndex = try require(kanjiCandidates.firstIndex(of: "漢字"), "漢字 candidate missing: \(kanjiCandidates)")
    let kanjiHiraganaIndex = try require(kanjiCandidates.firstIndex(of: "かんじ"), "かんじ candidate missing")
    let kanjiKatakanaIndex = try require(kanjiCandidates.firstIndex(of: "カンジ"), "カンジ candidate missing")
    try expect(kanjiIndex < kanjiHiraganaIndex, "漢字 must precede かんじ: \(kanjiCandidates)")
    try expect(kanjiIndex < kanjiKatakanaIndex, "漢字 must precede カンジ: \(kanjiCandidates)")

    let hashiCandidates = generator.generate(rawBuffer: "hashi", userDictionaryEntries: [])
    let hashiKanji = try require(hashiCandidates.firstIndex(of: "橋"), "橋 candidate missing: \(hashiCandidates)")
    let hashiKanji2 = try require(hashiCandidates.firstIndex(of: "箸"), "箸 candidate missing: \(hashiCandidates)")
    let hashiHiragana = try require(hashiCandidates.firstIndex(of: "はし"), "はし candidate missing")
    let hashiKatakana = try require(hashiCandidates.firstIndex(of: "ハシ"), "ハシ candidate missing")
    try expect(hashiKanji < hashiHiragana, "橋 must precede はし: \(hashiCandidates)")
    try expect(hashiKanji < hashiKatakana, "橋 must precede ハシ: \(hashiCandidates)")
    try expect(hashiKanji2 < hashiHiragana, "箸 must precede はし: \(hashiCandidates)")
    try expect(hashiKanji2 < hashiKatakana, "箸 must precede ハシ: \(hashiCandidates)")
    try expect(!hashiCandidates.contains("派し"), "noisy sahen stem 派し must be excluded: \(hashiCandidates)")

    let kouCandidates = generator.generate(rawBuffer: "kou", userDictionaryEntries: [])
    try expect(kouCandidates.count > 100, "full static dictionary should surface broad homophone kanji for kou: \(kouCandidates.count)")
    for kanji in ["考", "行", "光", "広", "講"] {
        try expect(kouCandidates.contains(kanji), "kou should include common single kanji \(kanji)")
    }

    let kakkoCandidates = generator.generate(rawBuffer: "kakko", userDictionaryEntries: [])
    try expect(Array(kakkoCandidates.prefix(3)) == ["（）", "「」", "【】"], "symbol-primary kakko should lead with brackets: \(kakkoCandidates.prefix(8))")
    try expect(kakkoCandidates.contains("括弧"), "kakko should keep 括弧 reachable: \(kakkoCandidates.prefix(12))")

    let yajirushiCandidates = generator.generate(rawBuffer: "yajirushi", userDictionaryEntries: [])
    try expect(Array(yajirushiCandidates.prefix(3)) == ["→", "←", "↑"], "symbol-primary yajirushi should lead with arrows: \(yajirushiCandidates.prefix(8))")
    try expect(yajirushiCandidates.contains("矢印"), "yajirushi should keep 矢印 reachable: \(yajirushiCandidates.prefix(12))")

    let fuinkiCandidates = generator.generate(rawBuffer: "fuinki", userDictionaryEntries: [])
    try expect(fuinkiCandidates.contains("雰囲気"), "reading_correction should resolve fuinki -> 雰囲気: \(fuinkiCandidates)")

    let wabisabiCandidates = generator.generate(rawBuffer: "wabisabi", userDictionaryEntries: [])
    try expect(wabisabiCandidates.contains("侘び寂び"), "dictionary_manual should resolve wabisabi -> 侘び寂び: \(wabisabiCandidates)")

    let jishoCandidates = generator.generate(rawBuffer: "jisho", userDictionaryEntries: [])
    try expect(!jishoCandidates.contains("侍しょ"), "noisy stem 侍しょ must be filtered out: \(jishoCandidates)")

    let inuCandidates = generator.generate(rawBuffer: "inu", userDictionaryEntries: [])
    try expect(inuCandidates.first == "犬", "general word inu should keep 犬 first: \(inuCandidates.prefix(6))")
    try expect(inuCandidates.contains("🐶"), "inu should include emoji 🐶: \(inuCandidates)")

    let kaomojiCandidates = generator.generate(rawBuffer: "kaomoji", userDictionaryEntries: [])
    try expect(kaomojiCandidates.first == "＼(^o^)／", "emoticon-primary kaomoji should lead with emoticons: \(kaomojiCandidates.prefix(6))")
}

try run("slow request response is discarded when Tab starts candidate selection") {
    let session = TyperetInputSession()
    session.insert("kaite")
    let request = try require(session.enqueueFinalEnterRequest().request, "slow request should start")
    try expect(session.activeSlowRequestForCurrentInput() != nil, "active slow request should be visible before Tab")
    try expect(session.handleTab { ["候補1", "候補2"] } == .started, "Tab should enter candidate selection")
    try expect(session.activeSlowRequestForCurrentInput() == nil, "Tab should invalidate active slow request")
    try expect(
        session.completeConversionRequest(
            id: request.id,
            rawPrefix: request.rawPrefix,
            commitText: "LLM結果"
        ) == nil,
        "delayed slow response must be discarded during candidate selection"
    )
    try expect(session.isSelectingCandidate, "candidate selection must remain active")
    try expect(session.snapshot.rawBuffer == "kaite", "raw buffer must remain intact")
    try expect(session.selectedCandidateText == "候補1", "selected candidate must remain first candidate")
}

try run("tab candidate selection starts only for non-empty raw input and cycles with wraparound") {
    let session = TyperetInputSession()
    var providerCallCount = 0
    let emptyOutcome = session.handleTab {
        providerCallCount += 1
        return ["候補"]
    }
    try expect(emptyOutcome == .notHandled, "empty raw buffer Tab must not be handled")
    try expect(providerCallCount == 0, "empty raw buffer Tab must not generate candidates")
    try expect(!session.isSelectingCandidate, "empty raw buffer must not enter candidate selection")

    session.insert("kaite")
    let startOutcome = session.handleTab {
        providerCallCount += 1
        return ["候補1", "候補2", "候補1", "", "候補3"]
    }
    try expect(startOutcome == .started, "Tab on raw input should start selection")
    try expect(providerCallCount == 1, "candidate provider should run once on start")
    try expect(session.isSelectingCandidate, "selection should be active")
    try expect(session.candidateList == ["候補1", "候補2", "候補3"], "candidates should be deduped and non-empty")
    try expect(session.selectedCandidateText == "候補1", "first candidate should be selected")
    try expect(session.displayText() == "候補1", "marked text should reflect selected candidate")
    try expect(session.displayCursorUTF16Offset() == "候補1".utf16.count, "cursor should follow selected candidate")

    try expect(session.handleTab { providerCallCount += 1; return [] } == .advanced(selectedIndex: 1), "Tab should move to next candidate")
    try expect(providerCallCount == 1, "Tab while selecting must not regenerate candidates")
    try expect(session.selectedCandidateText == "候補2", "second candidate should be selected")
    try expect(session.handleTab { [] } == .advanced(selectedIndex: 2), "Tab should move forward")
    try expect(session.handleTab { [] } == .advanced(selectedIndex: 0), "Tab should wrap to first candidate")
    try expect(session.retreatCandidateSelection(), "previous candidate should work")
    try expect(session.selectedCandidateText == "候補3", "previous should wrap to last candidate")
}

try run("candidate selection handles Enter Esc Backspace and normal-character commit transitions") {
    let session = TyperetInputSession()
    session.insert("kaite")
    try expect(session.handleTab { ["候補1", "候補2"] } == .started, "selection should start")
    try expect(session.retreatCandidateSelection(), "shift-tab should move backward")
    let enterDecision = try require(session.commitSelectedCandidateAndClear(), "Enter should commit selected candidate")
    try expect(enterDecision.commitText == "候補2", "Enter should commit the selected candidate")
    try expect(session.snapshot.rawBuffer.isEmpty, "Enter should clear composition")
    try expect(!session.isSelectingCandidate, "Enter should close candidate selection")

    session.insert("kaite")
    try expect(session.handleTab { ["候補1", "候補2"] } == .started, "selection should start again")
    try expect(session.cancelCandidateSelection(), "Esc should cancel candidate selection")
    try expect(!session.isSelectingCandidate, "Esc should return to raw editing")
    try expect(session.snapshot.rawBuffer == "kaite", "Esc should preserve raw buffer")
    try expect(session.displayText() == "kaite", "Esc should restore raw marked text")
    _ = session.clear()
    try expect(session.snapshot.rawBuffer.isEmpty, "second Esc clear should clear raw buffer")

    session.insert("ab")
    try expect(session.handleTab { ["候補"] } == .started, "selection should start for backspace test")
    session.backspace()
    try expect(!session.isSelectingCandidate, "Backspace should close candidate selection")
    try expect(session.snapshot.rawBuffer == "a", "Backspace should delete one raw character")
    try expect(session.displayText() == "a", "Backspace should restore raw marked text")
    session.backspace()
    try expect(session.snapshot.rawBuffer.isEmpty, "Backspace should empty raw buffer")

    session.insert("kaite")
    try expect(session.handleTab { ["候補1", "候補2"] } == .started, "selection should start for next input test")
    let committed = try require(session.commitSelectedCandidateAndClear(), "normal input should commit selected candidate first")
    try expect(committed.commitText == "候補1", "committed candidate mismatch")
    session.insert("/")
    try expect(session.snapshot.rawBuffer == "/", "new character input should start a fresh raw composition")
    try expect(session.displayText() == "/", "new raw character should be marked")
    try expect(!session.retreatCandidateSelection(), "Shift+Tab without selection must not be handled")
}

try run("direct conversion F6-F9 converts raw buffer, cycles F9 case, and handles Enter Esc Backspace Tab") {
    let session = TyperetInputSession()
    try expect(session.applyDirectConversion(.hiragana) == nil, "empty raw buffer F6 must not convert")
    try expect(!session.isDirectConverting, "empty raw buffer must not enter direct conversion")

    session.insert("nihongo")
    let request = try require(session.enqueueFinalEnterRequest().request, "slow request should start")
    try expect(session.applyDirectConversion(.hiragana) == "にほんご", "F6 should convert to hiragana")
    try expect(session.isDirectConverting, "direct conversion should be active")
    try expect(session.directConversionMode == .hiragana, "mode should be hiragana")
    try expect(session.displayText() == "にほんご", "marked text should show hiragana")
    try expect(session.displayCursorUTF16Offset() == "にほんご".utf16.count, "cursor should be at end of preview")
    try expect(session.activeSlowRequestForCurrentInput() == nil, "direct conversion must invalidate active slow request")
    try expect(
        session.completeConversionRequest(id: request.id, rawPrefix: request.rawPrefix, commitText: "日本語") == nil,
        "stale slow response must be discarded during direct conversion"
    )

    try expect(session.applyDirectConversion(.fullwidthKatakana) == "ニホンゴ", "F7 should convert to full-width katakana")
    try expect(session.displayText() == "ニホンゴ", "marked text should show full-width katakana")

    try expect(session.applyDirectConversion(.halfwidthKatakana) == "ﾆﾎﾝｺﾞ", "F8 should convert to half-width katakana")
    try expect(session.displayText() == "ﾆﾎﾝｺﾞ", "marked text should show half-width katakana")

    try expect(session.applyDirectConversion(.fullwidthAlphanumeric) == "ｎｉｈｏｎｇｏ", "1st F9 should convert as-typed")
    try expect(session.applyDirectConversion(.fullwidthAlphanumeric) == "ＮＩＨＯＮＧＯ", "2nd F9 should cycle to uppercase")
    try expect(session.applyDirectConversion(.fullwidthAlphanumeric) == "Ｎｉｈｏｎｇｏ", "3rd F9 should cycle to capitalized")
    try expect(session.applyDirectConversion(.fullwidthAlphanumeric) == "ｎｉｈｏｎｇｏ", "4th F9 should wrap to as-typed")

    // Tab during direct conversion switches cleanly into candidate selection.
    try expect(session.handleTab { ["日本語", "にほんご"] } == .started, "Tab during direct conversion should start candidates")
    try expect(session.isSelectingCandidate, "candidate selection should be active")
    try expect(!session.isDirectConverting, "direct conversion should clear when Tab opens candidates")
    try expect(session.displayText() == "日本語", "marked text should switch to first candidate")

    // F8 during candidate selection switches cleanly back to direct conversion.
    try expect(session.applyDirectConversion(.halfwidthKatakana) == "ﾆﾎﾝｺﾞ", "F8 during candidate selection should switch to half-width katakana")
    try expect(!session.isSelectingCandidate, "candidate selection should clear on F8")
    try expect(session.isDirectConverting, "direct conversion should be active")

    // Enter commits direct conversion immediately.
    let committed = try require(session.commitDirectConversionAndClear(), "Enter should commit direct conversion")
    try expect(committed.commitText == "ﾆﾎﾝｺﾞ", "committed text mismatch")
    try expect(session.snapshot.rawBuffer.isEmpty, "commit should clear raw buffer")
    try expect(!session.isDirectConverting, "commit should exit direct conversion")

    // Esc cancels direct conversion and restores raw text.
    session.insert("tesuto")
    try expect(session.applyDirectConversion(.fullwidthKatakana) == "テスト", "F7 mismatch")
    try expect(session.cancelDirectConversion(), "Esc should cancel direct conversion")
    try expect(!session.isDirectConverting, "direct conversion should be inactive after Esc")
    try expect(session.displayText() == "tesuto", "raw marked text should be restored on Esc")

    // Backspace cancels direct conversion and deletes one raw character.
    try expect(session.applyDirectConversion(.hiragana) == "てすと", "F6 mismatch")
    session.backspace()
    try expect(!session.isDirectConverting, "Backspace should exit direct conversion")
    try expect(session.snapshot.rawBuffer == "tesut", "Backspace should delete one raw char")
    try expect(session.displayText() == "tesut", "marked text should reflect shortened raw buffer")

    // Cursor movement cancels direct conversion and restores raw text.
    try expect(session.applyDirectConversion(.fullwidthAlphanumeric) == "ｔｅｓｕｔ", "F9 mismatch")
    _ = session.moveCursorLeft()
    try expect(!session.isDirectConverting, "cursor move should exit direct conversion")
    try expect(session.displayText() == "tesut", "cursor move should restore raw marked text")
    try expect(session.displayCursorUTF16Offset() == 4, "cursor should move inside raw buffer")
}

try run("editing context chunk propagation carries 80-char before and strips after on auto chunks") {
    try expect(TyperetEditingContext.defaultBeforeLimit == 80, "defaultBeforeLimit should be 80")
    try expect(TyperetEditingContext.defaultAfterLimit == 80, "defaultAfterLimit should be 80")

    let baseBefore = String(repeating: "あ", count: 60)
    let base = TyperetEditingContext(
        appName: "T3 Code",
        appContext: TyperetAppContext(windowTitle: "Editor"),
        hasCursorContext: true,
        before: baseBefore,
        selected: "選択",
        after: "既存の右文脈。",
        beforeTruncated: false,
        selectedTruncated: false,
        afterTruncated: true
    )

    let firstAuto = try require(
        TyperetEditingContext.forChunk(base: base, committedPrefix: "", includeAfter: false),
        "first auto chunk context should exist"
    )
    try expect(firstAuto.before == baseBefore, "first auto chunk should keep base before")
    try expect(!firstAuto.beforeTruncated, "first auto chunk should preserve beforeTruncated")
    try expect(firstAuto.selected == "選択", "first chunk before any commit may retain selected")
    try expect(firstAuto.after.isEmpty && !firstAuto.afterTruncated, "auto chunk must omit after context")

    let committed = String(repeating: "漢", count: 35)
    let secondAuto = try require(
        TyperetEditingContext.forChunk(base: base, committedPrefix: committed, includeAfter: false),
        "second auto chunk context should exist"
    )
    try expect(secondAuto.before.count == 80, "before should be truncated to 80 chars")
    try expect(
        secondAuto.before == String(repeating: "あ", count: 45) + committed,
        "before should keep the latest 80 chars including committed chunk"
    )
    try expect(secondAuto.beforeTruncated, "truncated combined before must set beforeTruncated")
    try expect(secondAuto.selected.isEmpty, "selected must be cleared once a prior chunk committed")
    try expect(secondAuto.after.isEmpty && !secondAuto.afterTruncated, "auto chunk must omit after context")

    let finalEnter = try require(
        TyperetEditingContext.forChunk(base: base, committedPrefix: committed, includeAfter: true),
        "final Enter context should exist"
    )
    try expect(finalEnter.before == secondAuto.before, "final Enter must keep chained 80-char before")
    try expect(finalEnter.beforeTruncated, "final Enter must keep beforeTruncated")
    try expect(finalEnter.after == "既存の右文脈。", "final Enter must restore editor after context")
    try expect(finalEnter.afterTruncated, "final Enter must preserve afterTruncated")

    let fromNilBase = try require(
        TyperetEditingContext.forChunk(base: nil, committedPrefix: "明日の会議は、", includeAfter: false),
        "committed chunk should synthesize left context even when base context was nil"
    )
    try expect(fromNilBase.before == "明日の会議は、", "synthesized before mismatch")
    try expect(fromNilBase.after.isEmpty, "synthesized auto chunk must have empty after")
    try expect(
        TyperetEditingContext.forChunk(base: nil, committedPrefix: "", includeAfter: false) == nil,
        "nil base with empty committed prefix should stay nil"
    )
}

try run("boundary splitter trigger enforces model-driven cadence, safe async append matching, and meta loading") {
    var trigger = TyperetBoundarySplitterTrigger()

    // Below default triggerLength (12) never probes
    let short11 = String(repeating: "a", count: 11)
    try expect(
        trigger.nextProbe(lockedPrefixLength: 0, unlockedRawSuffix: short11) == nil,
        "11-char body must not trigger boundary probe"
    )

    // At 12 chars triggers initial probe
    let body12 = "kyounoyoteih"
    try expect(body12.count == 12, "test setup sanity: 12 chars")
    let probe1 = try require(
        trigger.nextProbe(lockedPrefixLength: 0, unlockedRawSuffix: "  " + body12),
        "12-char body should trigger initial probe"
    )
    try expect(probe1.leadingWhitespace == "  ", "probe leadingWhitespace mismatch")
    try expect(probe1.body == body12, "probe body mismatch")

    // On WAIT, backs off by +2 chars (14)
    trigger.recordWait(for: probe1)
    try expect(trigger.nextTriggerLength == 14, "WAIT must advance nextTriggerLength to 14")
    try expect(
        trigger.nextProbe(lockedPrefixLength: 0, unlockedRawSuffix: "  " + body12 + "a") == nil,
        "13-char body after WAIT must wait until 14"
    )
    let body16 = "kyounoyoteiha ar"
    try expect(body16.count == 16, "test setup sanity: 16 chars")
    let probe2 = try require(
        trigger.nextProbe(lockedPrefixLength: 0, unlockedRawSuffix: "  " + body16),
        "16-char body should trigger retry probe"
    )
    try expect(probe2.body == body16, "retry probe body mismatch")

    // makeMatch accepts short model-chosen splitIdx (no 15-char / 10-char rule) and slices trailing whitespace
    let splitIdx = 13 // right after "kyounoyoteiha" before " "
    let resolved = try require(
        trigger.makeMatch(splitIdx: splitIdx, probe: probe2, currentUnlockedRawSuffix: "  " + body16 + "i"),
        "valid short splitIdx with appended tail should produce match"
    )
    try expect(resolved.leadingWhitespace == "  ", "resolved leadingWhitespace mismatch")
    try expect(resolved.match.conversionRawInput == "kyounoyoteiha", "conversionRawInput mismatch")
    try expect(resolved.match.trailingWhitespace == " ", "trailingWhitespace mismatch")
    try expect(resolved.match.rawPrefix == "kyounoyoteiha ", "rawPrefix mismatch")

    // makeMatch also preserves inline whitespace when splitIdx lands right after the space
    let resolvedAfterSpace = try require(
        trigger.makeMatch(splitIdx: 14, probe: probe2, currentUnlockedRawSuffix: "  " + body16 + "i"),
        "splitIdx immediately after inline whitespace should preserve trailingWhitespace"
    )
    try expect(resolvedAfterSpace.match.conversionRawInput == "kyounoyoteiha", "after-space conversionRawInput mismatch")
    try expect(resolvedAfterSpace.match.trailingWhitespace == " ", "after-space trailingWhitespace mismatch")
    try expect(resolvedAfterSpace.match.rawPrefix == "kyounoyoteiha ", "after-space rawPrefix mismatch")

    // makeMatch rejects physically invalid splitIdx (<1 or ==body.count) and edited probe body
    try expect(
        trigger.makeMatch(splitIdx: 0, probe: probe2, currentUnlockedRawSuffix: "  " + body16) == nil,
        "splitIdx < 1 must be rejected"
    )
    try expect(
        trigger.makeMatch(splitIdx: body16.count, probe: probe2, currentUnlockedRawSuffix: "  " + body16) == nil,
        "splitIdx == body.count (violating physical tailMargin 1) must be rejected"
    )
    try expect(
        trigger.makeMatch(splitIdx: splitIdx, probe: probe2, currentUnlockedRawSuffix: "  " + String(body16.dropLast())) == nil,
        "backspacing inside probed body must reject stale match"
    )

    // Split commit resets trigger back to 12 for remaining suffix
    trigger.recordSplitCommitted(nextLockedPrefixLength: 16)
    try expect(trigger.nextTriggerLength == 12, "split commit must reset nextTriggerLength to 12")

    // Backspacing below 12 also resets trigger back to 12
    trigger.recordWait(for: probe2)
    try expect(trigger.nextTriggerLength == 18, "WAIT at 16 must advance nextTriggerLength to 18")
    try expect(
        trigger.nextProbe(lockedPrefixLength: 16, unlockedRawSuffix: short11) == nil,
        "dropping below 12 must not probe"
    )
    try expect(trigger.nextTriggerLength == 12, "dropping below 12 must reset nextTriggerLength to 12")

    // fromModelMeta reads trigger/span config directly from mlx_splitter_meta.json
    let metaDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-splitter-meta-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: metaDir) }
    try FileManager.default.createDirectory(at: metaDir, withIntermediateDirectories: true)
    let metaJSON = """
    {"trigger_len": 10, "retry_step": 3, "min_commit_len": 1, "tail_margin": 1}
    """
    try Data(metaJSON.utf8).write(to: metaDir.appendingPathComponent("mlx_splitter_meta.json"))
    let loaded = TyperetBoundarySplitterTrigger.fromModelMeta(in: metaDir)
    try expect(loaded.triggerLength == 10 && loaded.retryStep == 3, "fromModelMeta must read trigger_len/retry_step")
    try expect(loaded.minCommitLength == 1 && loaded.tailMargin == 1, "fromModelMeta must read min_commit_len/tail_margin")
}

try run("boundary splitter paths checks required MLX files and helper resolution") {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-splitter-paths-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let fm = FileManager.default
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try expect(!TyperetBoundarySplitterPaths.hasRequiredModelFiles(in: dir), "empty dir must not satisfy model files")
    for name in TyperetBoundarySplitterPaths.requiredFilenames {
        try Data("x".utf8).write(to: dir.appendingPathComponent(name))
    }
    try expect(TyperetBoundarySplitterPaths.hasRequiredModelFiles(in: dir), "complete dir must satisfy model files")

    let helperDir = dir.appendingPathComponent("helpers", isDirectory: true)
    try fm.createDirectory(at: helperDir, withIntermediateDirectories: true)
    let splitterBin = helperDir.appendingPathComponent("typeret-boundary-splitter")
    fm.createFile(atPath: splitterBin.path, contents: Data("#!/bin/sh\n".utf8))
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: splitterBin.path)
    fm.createFile(atPath: helperDir.appendingPathComponent("mlx.metallib").path, contents: Data())
    let resolved = TyperetBoundarySplitterPaths.resolveEngineExecutable(helperDirectory: helperDir)
    try expect(resolved?.standardizedFileURL == splitterBin.standardizedFileURL, "must resolve typeret-boundary-splitter")

    let userDir = dir.appendingPathComponent("user-model", isDirectory: true)
    let bundledDir = dir.appendingPathComponent("bundled-model", isDirectory: true)
    try fm.createDirectory(at: userDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: bundledDir, withIntermediateDirectories: true)
    try expect(
        TyperetBoundarySplitterPaths.resolveModelDirectoryURL(
            userModelDirectory: userDir,
            bundledModelDirectory: bundledDir
        ) == nil,
        "must return nil when neither user nor bundled model exists"
    )
    for name in TyperetBoundarySplitterPaths.requiredFilenames {
        try Data("b".utf8).write(to: bundledDir.appendingPathComponent(name))
    }
    try expect(
        TyperetBoundarySplitterPaths.resolveModelDirectoryURL(
            userModelDirectory: userDir,
            bundledModelDirectory: bundledDir
        )?.standardizedFileURL == bundledDir.standardizedFileURL,
        "must fall back to bundled boundary-splitter model when user override is absent"
    )
    for name in TyperetBoundarySplitterPaths.requiredFilenames {
        try Data("u".utf8).write(to: userDir.appendingPathComponent(name))
    }
    try expect(
        TyperetBoundarySplitterPaths.resolveModelDirectoryURL(
            userModelDirectory: userDir,
            bundledModelDirectory: bundledDir
        )?.standardizedFileURL == userDir.standardizedFileURL,
        "must prefer user-local boundary-splitter model override when present"
    )
}

try run("input session serializes auto chunks and Enter while preserving suffix and edit invalidation") {
    let session = TyperetInputSession()

    let chunk1 = "ashitanokaigihayoteidoorigozennichijikara"
    let chunk2 = "soredeyoukenshohatoujitsumadenimatometeoku"

    // Full-buffer match without a tail must not enqueue as auto-chunk
    session.insert(chunk1)
    try expect(
        session.enqueueAutoChunkSplit(
            leadingWhitespace: "",
            match: TyperetAutoChunkSplitMatch(rawPrefix: chunk1, conversionRawInput: chunk1)
        ) == nil,
        "auto chunk must require remaining suffix"
    )

    session.insert("s")
    let first = try require(
        session.enqueueAutoChunkSplit(
            leadingWhitespace: "",
            match: TyperetAutoChunkSplitMatch(rawPrefix: chunk1, conversionRawInput: chunk1)
        ),
        "valid model split must enqueue first auto chunk"
    )
    try expect(first.startedImmediately, "first auto chunk should start immediately")
    try expect(first.request.kind == .autoChunk, "first request must be autoChunk")
    try expect(first.request.rawInput == chunk1, "first chunk rawInput mismatch")
    try expect(session.unlockedRawSuffix == "s", "unlocked suffix after chunk1 mismatch")

    // Keep typing chunk2 while chunk1 is still in-flight
    session.insert(String(chunk2.dropFirst()) + "m")
    let second = try require(
        session.enqueueAutoChunkSplit(
            leadingWhitespace: "",
            match: TyperetAutoChunkSplitMatch(rawPrefix: chunk2, conversionRawInput: chunk2)
        ),
        "second auto chunk should enqueue while first is still in flight"
    )
    try expect(!second.startedImmediately, "second auto chunk must wait serially behind first")
    try expect(second.request.rawInput == chunk2, "second chunk rawInput mismatch")
    try expect(session.queuedConversionRequests.count == 1, "one chunk should be queued")
    try expect(session.unlockedRawSuffix == "m", "unlocked suffix after chunk2 mismatch")

    // User finishes typing tail and presses Enter while chunk1 is still in flight
    session.insert("ata")
    let enterOutcome = session.enqueueFinalEnterRequest()
    try expect(enterOutcome.request == nil && enterOutcome.alreadyPending, "Enter while busy should queue final chunk")
    try expect(session.queuedConversionRequests.count == 2, "chunk2 and finalEnter should both be queued")
    try expect(session.queuedConversionRequests.last?.kind == .finalEnter, "last queued chunk must be finalEnter")
    try expect(session.queuedConversionRequests.last?.rawInput == "mata", "finalEnter rawInput mismatch")

    // Complete chunk1 -> commits chunk1 and promotes chunk2 serially
    let comp1 = try require(
        session.completeConversionRequest(
            id: first.request.id,
            rawPrefix: first.request.rawPrefix,
            commitText: "明日の会議は予定通り午前一時から"
        ),
        "chunk1 should complete"
    )
    try expect(comp1.decision.commitText == "明日の会議は予定通り午前一時から", "chunk1 commit mismatch")
    let promoted2 = try require(comp1.nextRequest, "chunk2 should be promoted next")
    try expect(promoted2.id == second.request.id && promoted2.kind == .autoChunk, "promoted chunk2 mismatch")
    try expect(session.snapshot.rawBuffer == chunk2 + "mata", "rawBuffer after chunk1 mismatch")

    // Complete chunk2 -> commits chunk2 and promotes finalEnter
    let comp2 = try require(
        session.completeConversionRequest(
            id: promoted2.id,
            rawPrefix: promoted2.rawPrefix,
            commitText: "それで要件書は当日までにまとめておく"
        ),
        "chunk2 should complete"
    )
    let promotedFinal = try require(comp2.nextRequest, "finalEnter should be promoted after chunk2")
    try expect(promotedFinal.kind == .finalEnter && promotedFinal.rawInput == "mata", "promoted finalEnter mismatch")
    try expect(session.snapshot.rawBuffer == "mata", "rawBuffer after chunk2 mismatch")

    // Complete finalEnter -> empties rawBuffer
    let comp3 = try require(
        session.completeConversionRequest(
            id: promotedFinal.id,
            rawPrefix: promotedFinal.rawPrefix,
            commitText: "また"
        ),
        "finalEnter should complete"
    )
    try expect(comp3.decision.commitText == "また", "finalEnter commit mismatch")
    try expect(comp3.nextRequest == nil, "no more queued chunks")
    try expect(session.snapshot.rawBuffer.isEmpty, "rawBuffer must be empty after finalEnter")
    try expect(!session.hasPendingConversion, "session should have no pending conversion")
}

try run("input session handles backspace cursor edit failure and Tab during auto chunk") {
    let session = TyperetInputSession()
    let chunk1 = "ashitanokaigihayoteidoorigozennichijikara"
    let match1 = TyperetAutoChunkSplitMatch(rawPrefix: chunk1, conversionRawInput: chunk1)

    // Backspace strictly past boundary keeps chunk1 valid and drops queued finalEnter;
    // backspacing onto the boundary invalidates chunk1 so Enter runs a fresh finalEnter with after context
    session.insert(chunk1 + "so")
    let req1 = try require(
        session.enqueueAutoChunkSplit(leadingWhitespace: "", match: match1)?.request,
        "chunk1 should start"
    )
    _ = session.enqueueFinalEnterRequest()
    try expect(session.queuedConversionRequests.count == 1, "finalEnter should be queued")
    session.backspace() // deletes "o" at offset chunk1.count + 1 (> end) -> chunk1 stays valid
    try expect(session.activeConversionRequest?.id == req1.id, "tail backspace strictly past boundary must preserve chunk1")
    try expect(session.queuedConversionRequests.isEmpty, "tail backspace must drop invalidated queued finalEnter")
    session.backspace() // deletes "s" at offset chunk1.count (== end) -> invalidates chunk1
    try expect(session.activeConversionRequest == nil, "emptying auto-chunk tail must invalidate auto-chunk")
    try expect(session.activeSlowRequestForCurrentInput() == nil, "auto-chunk must not be promoted as finalEnter without after")
    try expect(
        session.completeConversionRequest(id: req1.id, rawPrefix: req1.rawPrefix, commitText: "古い") == nil,
        "stale chunk1 must be rejected after tail deletion"
    )
    let freshFinal = session.enqueueFinalEnterRequest()
    try expect(freshFinal.request?.kind == .finalEnter, "Enter after emptying tail should start a fresh finalEnter")

    // Moving cursor inside an in-flight auto-chunk cancels it immediately
    _ = session.clear()
    session.insert(chunk1 + "so")
    let cursorReq = try require(
        session.enqueueAutoChunkSplit(leadingWhitespace: "", match: match1)?.request,
        "chunk should start"
    )
    _ = session.moveCursorLeft() // still at chunk1.count + 1
    _ = session.moveCursorLeft() // at chunk1.count (boundary)
    try expect(session.activeConversionRequest?.id == cursorReq.id, "cursor at tail boundary keeps chunk1")
    _ = session.moveCursorLeft() // now INSIDE chunk1
    try expect(session.activeConversionRequest == nil, "moving cursor inside active auto-chunk must cancel it")

    // Config reload invalidation clears active & queued chunks while keeping rawBuffer editable
    _ = session.clear()
    session.insert(chunk1 + "so")
    let reloadReq = try require(
        session.enqueueAutoChunkSplit(leadingWhitespace: "", match: match1)?.request,
        "chunk should start"
    )
    _ = session.enqueueFinalEnterRequest()
    session.invalidatePendingConversions()
    try expect(!session.hasPendingConversion, "invalidatePendingConversions must clear active and queued chunks")
    try expect(session.snapshot.rawBuffer == chunk1 + "so", "rawBuffer must stay intact after reload invalidation")
    try expect(
        session.completeConversionRequest(id: reloadReq.id, rawPrefix: reloadReq.rawPrefix, commitText: "古い") == nil,
        "pre-reload response must be rejected"
    )

    // Typing AFTER a queued finalEnter must NOT retroactively invalidate earlier auto-chunk or finalEnter (P1-1)
    _ = session.clear()
    session.insert("kyouhaikimasuyo.soredesu.")
    let p11Match = TyperetAutoChunkSplitMatch(rawPrefix: "kyouhaikimasuyo.", conversionRawInput: "kyouhaikimasuyo.")
    let p11First = try require(
        session.enqueueAutoChunkSplit(leadingWhitespace: "", match: p11Match)?.request,
        "first sentence should split"
    )
    let p11Enter = session.enqueueFinalEnterRequest()
    try expect(p11Enter.request == nil && p11Enter.alreadyPending, "Enter should queue soredesu.")
    session.insert("a")
    try expect(session.activeConversionRequest?.id == p11First.id, "typing after Enter must keep earlier auto-chunk valid")
    try expect(session.queuedConversionRequests.count == 1, "typing after Enter must keep queued finalEnter intact")
    try expect(session.queuedConversionRequests[0].rawInput == "soredesu.", "queued finalEnter rawInput mismatch")

    // Whitespace-only Enter after pending conversion queues directWhitespace in order,
    // and autoChunk preserves leadingWhitespace when continuing after whitespace
    _ = session.clear()
    session.insert(chunk1 + "foo")
    let wsChunk1 = try require(
        session.enqueueAutoChunkSplit(leadingWhitespace: "", match: match1)?.request,
        "chunk should start"
    )
    _ = session.enqueueFinalEnterRequest() // queues "foo"
    session.insert(" ")
    let spaceEnter = session.enqueueFinalEnterRequest()
    try expect(spaceEnter.request == nil && spaceEnter.alreadyPending, "whitespace-only Enter should queue directWhitespace")
    try expect(session.queuedConversionRequests.count == 2, "foo and directWhitespace should both be queued")
    try expect(session.queuedConversionRequests[1].kind == .directWhitespace, "queued whitespace must be directWhitespace")
    try expect(session.queuedConversionRequests[1].rawPrefix == " ", "directWhitespace rawPrefix mismatch")

    // Complete chunk1 -> foo -> directWhitespace in strict order
    let wsDone1 = try require(
        session.completeConversionRequest(id: wsChunk1.id, rawPrefix: wsChunk1.rawPrefix, commitText: "明日の会議は"),
        "wsChunk1 should complete"
    )
    let wsFoo = try require(wsDone1.nextRequest, "foo should be promoted next")
    let wsDone2 = try require(
        session.completeConversionRequest(id: wsFoo.id, rawPrefix: wsFoo.rawPrefix, commitText: "ふー"),
        "foo should complete"
    )
    let wsSpace = try require(wsDone2.nextRequest, "directWhitespace should be promoted next")
    try expect(wsSpace.kind == .directWhitespace, "promoted chunk must be directWhitespace")
    let wsDone3 = try require(
        session.completeConversionRequest(id: wsSpace.id, rawPrefix: wsSpace.rawPrefix, commitText: wsSpace.rawPrefix),
        "directWhitespace should complete"
    )
    try expect(wsDone3.decision.commitText == " ", "directWhitespace commit mismatch")
    try expect(session.snapshot.rawBuffer.isEmpty, "rawBuffer must be empty after directWhitespace")

    // autoChunk after leading space preserves leadingWhitespace and trailingWhitespace
    _ = session.clear()
    session.insert(" kyouhaikimasuyo. s")
    let leadingMatch = TyperetAutoChunkSplitMatch(
        rawPrefix: "kyouhaikimasuyo. ",
        conversionRawInput: "kyouhaikimasuyo.",
        trailingWhitespace: " "
    )
    let leadingAuto = try require(
        session.enqueueAutoChunkSplit(leadingWhitespace: " ", match: leadingMatch)?.request,
        "leading-space autoChunk should start"
    )
    try expect(leadingAuto.leadingWhitespace == " ", "autoChunk leadingWhitespace mismatch")
    try expect(leadingAuto.rawInput == "kyouhaikimasuyo.", "autoChunk rawInput mismatch")
    try expect(leadingAuto.trailingWhitespace == " ", "autoChunk trailingWhitespace mismatch")
    let leadingAutoDone = try require(
        session.completeConversionRequest(id: leadingAuto.id, rawPrefix: leadingAuto.rawPrefix, commitText: "今日は行きますよ。"),
        "leading-space autoChunk should complete"
    )
    try expect(leadingAutoDone.decision.commitText == " 今日は行きますよ。 ", "autoChunk must preserve leading and trailing whitespace")
    try expect(session.snapshot.rawBuffer == "s", "remaining suffix after leading-space autoChunk mismatch")

    _ = session.clear()
    session.insert(" bar")
    let leadingSpaceReq = try require(session.enqueueFinalEnterRequest().request, "leading-space input should start")
    try expect(leadingSpaceReq.rawInput == "bar", "leading whitespace should be separated from conversion rawInput")
    try expect(leadingSpaceReq.leadingWhitespace == " ", "leading whitespace should be preserved")
    let leadingSpaceDone = try require(
        session.completeConversionRequest(
            id: leadingSpaceReq.id,
            rawPrefix: leadingSpaceReq.rawPrefix,
            commitText: "ばー"
        ),
        "leading-space conversion should complete"
    )
    try expect(leadingSpaceDone.decision.commitText == " ばー", "leading whitespace must be restored on commit")

    // Mid-buffer cursor must not trigger auto-chunk
    _ = session.clear()
    session.insert(chunk1 + "so")
    _ = session.moveCursorLeft()
    try expect(
        session.enqueueAutoChunkSplit(leadingWhitespace: "", match: match1) == nil,
        "non-end cursor must not auto-chunk"
    )

    // Failure clears active and queued chunks while retaining rawBuffer for retry
    _ = session.clear()
    session.insert(chunk1 + "so")
    let reqFail = try require(
        session.enqueueAutoChunkSplit(leadingWhitespace: "", match: match1)?.request,
        "chunk should start"
    )
    _ = session.enqueueFinalEnterRequest()
    try expect(session.failConversionRequest(id: reqFail.id, rawPrefix: reqFail.rawPrefix), "fail should match active")
    try expect(!session.hasPendingConversion, "failure must clear active and queued requests")
    try expect(session.snapshot.rawBuffer == chunk1 + "so", "failure must preserve full rawBuffer")
    let retryOutcome = session.enqueueFinalEnterRequest()
    try expect(retryOutcome.request?.rawInput == chunk1 + "so", "manual Enter retry should cover full rawBuffer")

    // Tab candidate selection invalidates pending auto-chunk and queued chunks
    _ = session.clear()
    session.insert(chunk1 + "so")
    _ = try require(session.enqueueAutoChunkSplit(leadingWhitespace: "", match: match1), "chunk should start")
    _ = session.enqueueFinalEnterRequest()
    try expect(session.handleTab { ["候補"] } == .started, "Tab should enter candidate selection")
    try expect(!session.hasPendingConversion, "Tab must invalidate pending auto/queued conversions")
}

try run("typeret FT configuration defaults autoChunkEnabled to true and round-trips false") {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-auto-chunk-config-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let configURL = directory.appendingPathComponent("config.json")

    // Legacy config without auto_chunk key should default to true
    let legacyJSON = #"{"schema_version":1,"mode":"server","base_url":"http://127.0.0.1:8000/v1"}"#
    try Data(legacyJSON.utf8).write(to: configURL)
    let legacyLoaded = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(legacyLoaded.autoChunkEnabled, "missing auto_chunk key must default to true")

    // Round-trip false
    let disabled = TyperetFTConfiguration(autoChunkEnabled: false)
    try disabled.save(configURL: configURL)
    let reloaded = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(!reloaded.autoChunkEnabled, "autoChunkEnabled=false should round-trip")
}

try run("editing context after-fallback resolver prevents unconverted romaji leak for long marked text") {
    // Client includes marked text at marked.location, shorter than afterLimit (80)
    let shortMarked = TyperetEditingContextPlanner.resolveAfterContext(
        plannedAfter: "RIGHT",
        alternateAfter: "kyouhaikimasuyo. sRIGHT",
        rawInput: "kyouhaikimasuyo. s"
    )
    try expect(shortMarked.text == "RIGHT" && !shortMarked.usedFallback, "must prefer plannedAfter and not leak ' s'")

    // Client includes marked text at marked.location, longer than afterLimit (80)
    let longMarked = "ashitanokaigihayoteidoorigozennichijikara,sorede" + String(repeating: "tsuzukete", count: 5)
    let longResolved = TyperetEditingContextPlanner.resolveAfterContext(
        plannedAfter: "RIGHT",
        alternateAfter: String(longMarked.prefix(80)),
        rawInput: longMarked
    )
    try expect(longResolved.text == "RIGHT" && !longResolved.usedFallback, "must not leak 80-char marked romaji prefix as after")

    // Client excludes marked text from string(from:) (e.g. Chromium) so alternateAfter is true after text
    let chromiumResolved = TyperetEditingContextPlanner.resolveAfterContext(
        plannedAfter: "",
        alternateAfter: "RIGHT",
        rawInput: longMarked
    )
    try expect(chromiumResolved.text == "RIGHT" && chromiumResolved.usedFallback, "fallback must still work when client excludes marked text")
}

try run("post-commit correction detects full delete and retype same reading with different surface") {
    let client = TyperetClientIdentity(bundleIdentifier: "com.example.Editor", processIdentifier: 42)
    let t0 = Date(timeIntervalSince1970: 1_000)
    var tracker = TyperetPostCommitCorrectionTracker()
    let first = tracker.recordCommit(
        compositionID: "c1",
        rawInput: "syousya",
        committedText: "商社",
        commitReason: "slow_conversion",
        clientIdentity: client,
        timestamp: t0
    )
    try expect(first == nil, "first commit must not emit a correction event")
    tracker.recordDelete(clientIdentity: client, timestamp: t0.addingTimeInterval(1.0))
    tracker.recordDelete(clientIdentity: client, timestamp: t0.addingTimeInterval(1.2))
    let event = try require(
        tracker.recordCommit(
            compositionID: "c2",
            rawInput: "shousya",
            committedText: "勝者",
            commitReason: "slow_conversion",
            clientIdentity: client,
            timestamp: t0.addingTimeInterval(3.5)
        ),
        "retype commit should emit correction event"
    )
    try expect(event.prevCompositionID == "c1" && event.newCompositionID == "c2", "composition ids mismatch")
    try expect(event.deletedChars == 2, "deleted chars mismatch")
    try expect(event.firstDeleteMs == 1_000, "first delete ms mismatch")
    try expect(event.elapsedMs == 3_500, "elapsed ms mismatch")
    try expect(event.surfaceChanged, "surface should change")
    try expect(!event.sameRaw, "different romaji spelling is not same raw")
    try expect(event.kanaOverlapRatio == 1.0, "same kana projection should fully overlap")
    try expect(event.likelyForcedCorrection, "same reading retype must be likely forced correction")
}

try run("post-commit correction detects partial tail delete followed by Tab candidate fix") {
    let client = TyperetClientIdentity(bundleIdentifier: "com.example.Editor", processIdentifier: 42)
    let t0 = Date(timeIntervalSince1970: 2_000)
    var tracker = TyperetPostCommitCorrectionTracker()
    _ = tracker.recordCommit(
        compositionID: "c1",
        rawInput: "annAde",
        committedText: "案Aで",
        commitReason: "slow_conversion",
        clientIdentity: client,
        timestamp: t0
    )
    tracker.recordDelete(clientIdentity: client, timestamp: t0.addingTimeInterval(0.4))
    let event = try require(
        tracker.recordCommit(
            compositionID: "c2",
            rawInput: "annAdesu",
            committedText: "案Aです",
            commitReason: "candidate_enter",
            clientIdentity: client,
            timestamp: t0.addingTimeInterval(1.0)
        ),
        "candidate Enter after tail delete should emit event"
    )
    try expect(event.deletedChars == 1, "deleted chars mismatch")
    try expect(event.surfaceChanged, "surface should change")
    try expect(event.newCommitReason == "candidate_enter", "reason mismatch")
    try expect(event.likelyForcedCorrection, "short backspace + candidate Enter must be likely forced correction")
}

try run("post-commit correction rejects unrelated reading prose rewrite") {
    let client = TyperetClientIdentity(bundleIdentifier: "com.example.Editor", processIdentifier: 42)
    let t0 = Date(timeIntervalSince1970: 3_000)
    var tracker = TyperetPostCommitCorrectionTracker()
    _ = tracker.recordCommit(
        compositionID: "c1",
        rawInput: "konnnitiha",
        committedText: "こんにちは",
        commitReason: "slow_conversion",
        clientIdentity: client,
        timestamp: t0
    )
    for offset in 0..<5 {
        tracker.recordDelete(
            clientIdentity: client,
            timestamp: t0.addingTimeInterval(0.2 * Double(offset + 1))
        )
    }
    let event = try require(
        tracker.recordCommit(
            compositionID: "c2",
            rawInput: "ohayougozaimasu",
            committedText: "おはようございます",
            commitReason: "slow_conversion",
            clientIdentity: client,
            timestamp: t0.addingTimeInterval(2.0)
        ),
        "unrelated commit after deletes should still emit observational event"
    )
    try expect(event.surfaceChanged, "surface should change")
    try expect(!event.sameRaw, "unrelated raw must not match")
    try expect(event.kanaOverlapRatio < 0.5, "unrelated reading should not strongly overlap")
    try expect(!event.likelyForcedCorrection, "unrelated prose rewrite must not be forced correction")
}

try run("post-commit correction resets on timeout, client change, and navigation") {
    let clientA = TyperetClientIdentity(bundleIdentifier: "com.example.Editor", processIdentifier: 42)
    let clientB = TyperetClientIdentity(bundleIdentifier: "com.example.Editor", processIdentifier: 43)
    let t0 = Date(timeIntervalSince1970: 4_000)

    var timedOut = TyperetPostCommitCorrectionTracker()
    _ = timedOut.recordCommit(
        compositionID: "c1",
        rawInput: "syousya",
        committedText: "商社",
        commitReason: "slow_conversion",
        clientIdentity: clientA,
        timestamp: t0
    )
    timedOut.recordDelete(clientIdentity: clientA, timestamp: t0.addingTimeInterval(1.0))
    try expect(
        timedOut.recordCommit(
            compositionID: "c2",
            rawInput: "shousya",
            committedText: "勝者",
            commitReason: "slow_conversion",
            clientIdentity: clientA,
            timestamp: t0.addingTimeInterval(16.0)
        ) == nil,
        "commit after 15s window must not emit event"
    )

    var switched = TyperetPostCommitCorrectionTracker()
    _ = switched.recordCommit(
        compositionID: "c1",
        rawInput: "syousya",
        committedText: "商社",
        commitReason: "slow_conversion",
        clientIdentity: clientA,
        timestamp: t0
    )
    switched.recordDelete(clientIdentity: clientA, timestamp: t0.addingTimeInterval(1.0))
    try expect(
        switched.recordCommit(
            compositionID: "c2",
            rawInput: "shousya",
            committedText: "勝者",
            commitReason: "slow_conversion",
            clientIdentity: clientB,
            timestamp: t0.addingTimeInterval(2.0)
        ) == nil,
        "client switch must reset tracker"
    )

    var navigated = TyperetPostCommitCorrectionTracker()
    _ = navigated.recordCommit(
        compositionID: "c1",
        rawInput: "annAde",
        committedText: "案Aで",
        commitReason: "slow_conversion",
        clientIdentity: clientA,
        timestamp: t0
    )
    navigated.recordDelete(clientIdentity: clientA, timestamp: t0.addingTimeInterval(0.5))
    navigated.reset()
    try expect(
        navigated.recordCommit(
            compositionID: "c2",
            rawInput: "annAdesu",
            committedText: "案Aです",
            commitReason: "candidate_enter",
            clientIdentity: clientA,
            timestamp: t0.addingTimeInterval(1.0)
        ) == nil,
        "navigation reset must discard pending delete"
    )

    var deleteFromOtherClient = TyperetPostCommitCorrectionTracker()
    _ = deleteFromOtherClient.recordCommit(
        compositionID: "c1",
        rawInput: "syousya",
        committedText: "商社",
        commitReason: "slow_conversion",
        clientIdentity: clientA,
        timestamp: t0
    )
    deleteFromOtherClient.recordDelete(clientIdentity: clientB, timestamp: t0.addingTimeInterval(0.5))
    try expect(
        deleteFromOtherClient.recordCommit(
            compositionID: "c2",
            rawInput: "syousya",
            committedText: "勝者",
            commitReason: "slow_conversion",
            clientIdentity: clientA,
            timestamp: t0.addingTimeInterval(1.0)
        ) == nil,
        "delete from another client must reset tracker"
    )
}

try run("post-commit correction compares committed text against deleted tail") {
    let client = TyperetClientIdentity(bundleIdentifier: "com.example.Editor", processIdentifier: 42)
    let t0 = Date(timeIntervalSince1970: 5_000)
    var tracker = TyperetPostCommitCorrectionTracker()
    _ = tracker.recordCommit(
        compositionID: "c1",
        rawInput: "koredesu",
        committedText: "これです",
        commitReason: "slow_conversion",
        clientIdentity: client,
        timestamp: t0
    )
    tracker.recordDelete(clientIdentity: client, timestamp: t0.addingTimeInterval(0.2))
    tracker.recordDelete(clientIdentity: client, timestamp: t0.addingTimeInterval(0.3))
    let event = try require(
        tracker.recordCommit(
            compositionID: "c2",
            rawInput: "desu",
            committedText: "です",
            commitReason: "slow_conversion",
            clientIdentity: client,
            timestamp: t0.addingTimeInterval(0.8)
        ),
        "suffix retype commit should still emit observational event"
    )
    try expect(!event.surfaceChanged, "restored deleted tail must not count as surface change")
    try expect(!event.likelyForcedCorrection, "restored identical tail must not be forced correction")
}

try run("post-commit correction survives raw-buffer edits before the next commit") {
    let client = TyperetClientIdentity(bundleIdentifier: "com.example.Editor", processIdentifier: 42)
    let t0 = Date(timeIntervalSince1970: 6_000)
    var tracker = TyperetPostCommitCorrectionTracker()
    _ = tracker.recordCommit(
        compositionID: "c1",
        rawInput: "annAde",
        committedText: "案Aで",
        commitReason: "slow_conversion",
        clientIdentity: client,
        timestamp: t0
    )
    tracker.recordDelete(clientIdentity: client, timestamp: t0.addingTimeInterval(0.2))
    // Editing/backspacing inside the replacement raw buffer does not reset the
    // tracker; the post-commit delete remains attached to the next commit.
    tracker.recordDelete(clientIdentity: client, timestamp: t0.addingTimeInterval(0.25))
    let event = try require(
        tracker.recordCommit(
            compositionID: "c2",
            rawInput: "annAdesu",
            committedText: "案Aです",
            commitReason: "candidate_enter",
            clientIdentity: client,
            timestamp: t0.addingTimeInterval(0.7)
        ),
        "tracking must remain intact across raw-buffer editing"
    )
    try expect(event.deletedChars == 2, "post-commit deletes must be retained")
    try expect(event.likelyForcedCorrection, "retained delete + candidate Enter should still be forced correction")
}

try run("post-commit correction tracks auto chunk and candidate then input commits") {
    let client = TyperetClientIdentity(bundleIdentifier: "com.example.Editor", processIdentifier: 42)
    let t0 = Date(timeIntervalSince1970: 7_000)
    for reason in ["auto_chunk_conversion", "candidate_then_input"] {
        var tracker = TyperetPostCommitCorrectionTracker()
        _ = tracker.recordCommit(
            compositionID: "c1",
            rawInput: "syousya",
            committedText: "商社",
            commitReason: "slow_conversion",
            clientIdentity: client,
            timestamp: t0
        )
        tracker.recordDelete(clientIdentity: client, timestamp: t0.addingTimeInterval(0.3))
        tracker.recordDelete(clientIdentity: client, timestamp: t0.addingTimeInterval(0.4))
        let event = try require(
            tracker.recordCommit(
                compositionID: "c2",
                rawInput: "shousya",
                committedText: "勝者",
                commitReason: reason,
                clientIdentity: client,
                timestamp: t0.addingTimeInterval(1.0)
            ),
            "\(reason) must emit post-commit correction event"
        )
        try expect(event.newCommitReason == reason, "tracked reason mismatch for \(reason)")
        try expect(event.likelyForcedCorrection, "\(reason) retype must count as forced correction")
    }
}

try run("post-commit correction prefers full-kana suffix for partial kanji correction") {
    let client = TyperetClientIdentity(bundleIdentifier: "com.example.Editor", processIdentifier: 42)
    let t0 = Date(timeIntervalSince1970: 8_000)
    var tracker = TyperetPostCommitCorrectionTracker()
    _ = tracker.recordCommit(
        compositionID: "c1",
        rawInput: "karegasyousya",
        committedText: "彼が商社",
        commitReason: "slow_conversion",
        clientIdentity: client,
        timestamp: t0
    )
    tracker.recordDelete(clientIdentity: client, timestamp: t0.addingTimeInterval(0.2))
    tracker.recordDelete(clientIdentity: client, timestamp: t0.addingTimeInterval(0.3))
    let event = try require(
        tracker.recordCommit(
            compositionID: "c2",
            rawInput: "shousha",
            committedText: "勝者",
            commitReason: "slow_conversion",
            clientIdentity: client,
            timestamp: t0.addingTimeInterval(0.9)
        ),
        "partial kanji correction should emit event"
    )
    try expect(event.surfaceChanged, "kanji surface changed")
    try expect(event.kanaDistance == 0, "full-kana suffix match should report zero distance")
    try expect(event.kanaOverlapRatio == 1.0, "full-kana suffix match should report full overlap")
    try expect(event.likelyForcedCorrection, "same reading partial correction must be likely forced correction")
}

try run("user dictionary persists entry source, suppressed auto readings, and atomic mutate") {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-auto-dict-store-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let dictURL = directory.appendingPathComponent("dictionary.json")
    let store = TyperetUserDictionaryStore(dictionaryURL: dictURL)

    let first = try store.mutate { dict -> TyperetUserDictionaryEntry in
        try dict.addEntry(reading: "mozc", surface: "mozc", enabled: true, source: .autoLearned)
    }
    try expect(first.result.source == .autoLearned, "auto-learned source must be preserved")

    // Reload from a fresh store instance to verify disk persistence of source + suppression
    let freshStore = TyperetUserDictionaryStore(dictionaryURL: dictURL)
    let loaded = freshStore.currentDictionary()
    try expect(loaded.entries.count == 1 && loaded.entries[0].source == .autoLearned, "source must persist to dictionary.json")

    // Deleting an auto-learned entry suppresses its reading
    let removed = try store.mutate { dict -> Bool in
        dict.removeEntry(id: first.result.id)
    }
    try expect(removed.result, "removeEntry must succeed")
    try expect(removed.dictionary.suppressedAutoReadings.contains("mozc"), "deleting auto-learned entry must record suppression")

    // Manually re-adding clears suppression and records .manual source
    let readded = try store.mutate { dict -> TyperetUserDictionaryEntry in
        try dict.addEntry(reading: "mozc", surface: "Mozc", enabled: true, source: .manual)
    }
    try expect(readded.result.source == .manual, "manual add must set .manual source")
    try expect(!readded.dictionary.suppressedAutoReadings.contains("mozc"), "manual add must clear auto suppression")

    // Corrupt file on disk must fail closed during mutate instead of clobbering with stale cache
    try Data("{not valid json".utf8).write(to: dictURL)
    var didThrow = false
    do {
        _ = try store.mutate { dict in
            _ = try dict.addEntry(reading: "exner", surface: "exner", enabled: true, source: .autoLearned)
        }
    } catch {
        didThrow = true
    }
    try expect(didThrow, "mutate must fail closed when dictionary.json on disk is corrupt")
}

try run("FT configuration loads and saves auto_dictionary.enabled with default true") {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-auto-dict-cfg-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let configURL = directory.appendingPathComponent("config.json")

    let defaultCfg = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(defaultCfg.autoDictionaryEnabled, "auto_dictionary must default to true")

    var disabledCfg = defaultCfg
    disabledCfg.autoDictionaryEnabled = false
    try disabledCfg.save(configURL: configURL)
    let reloaded = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(!reloaded.autoDictionaryEnabled, "saved auto_dictionary=false must round-trip")
}

try run("auto-dictionary learner suggests OOV ASCII proper nouns after time-separated observations") {
    let words = TyperetEnglishWordList(words: ["issue", "stage", "commit", "model", "run", "fedora", "type", "less", "vast"])
    var learner = TyperetAutoDictionaryLearner(
        englishWordList: words,
        minOccurrences: 2,
        minSeparationSeconds: 180
    )
    let dict = TyperetUserDictionary()
    let t0 = Date(timeIntervalSince1970: 10_000)

    // First observation: no immediate suggestion
    let s1 = learner.observe(
        compositionID: "c1",
        editingContext: TyperetEditingContext(before: "google/mozc と chezmoi と Astra と vast.ai と DeepSeek と AJIMEE を使う"),
        appKey: "com.t3tools.t3code",
        existingDictionary: dict,
        now: t0
    )
    try expect(s1.isEmpty, "first observation must not trigger suggestion")

    // Duplicate composition ID or same editing box must not recount
    let sDup = learner.observe(
        compositionID: "c1",
        editingContext: TyperetEditingContext(before: "mozc chezmoi Astra vast.ai DeepSeek AJIMEE"),
        appKey: "com.t3tools.t3code",
        existingDictionary: dict,
        now: t0.addingTimeInterval(300)
    )
    try expect(sDup.isEmpty, "duplicate compositionID must be ignored")

    // Leave editing box (empty context) so words are not deduplicated as same-box
    _ = learner.observe(
        compositionID: "c2",
        editingContext: TyperetEditingContext(before: "別の入力欄"),
        appKey: "com.t3tools.t3code",
        existingDictionary: dict,
        now: t0.addingTimeInterval(60)
    )

    // Within < 180s in a different app: must NOT trigger (prevents copy-paste instant trigger)
    let sTooSoon = learner.observe(
        compositionID: "c3",
        editingContext: TyperetEditingContext(before: "mozc chezmoi Astra vast.ai deepseek AJIMEE"),
        appKey: "com.google.Chrome",
        existingDictionary: dict,
        now: t0.addingTimeInterval(120)
    )
    try expect(sTooSoon.isEmpty, "copying to another app within minSeparationSeconds must not trigger")

    // After >= 180s: triggers clean suggestions with canonical casing
    let s2 = learner.observe(
        compositionID: "c4",
        editingContext: TyperetEditingContext(before: "chezmoi と mozc と Astra と vast.ai と DeepSeek と AJIMEE"),
        appKey: "com.t3tools.t3code",
        existingDictionary: dict,
        now: t0.addingTimeInterval(240)
    )
    let map = Dictionary(uniqueKeysWithValues: s2.map { ($0.reading, $0.surface) })
    try expect(map["mozc"] == "mozc", "mozc must be suggested")
    try expect(map["chezmoi"] == "chezmoi", "chezmoi must be suggested")
    try expect(map["astra"] == "Astra", "Astra casing must be preserved")
    try expect(map["vast.ai"] == "vast.ai", "vast.ai structural product domain must be suggested")
    try expect(map["deepseek"] == "DeepSeek", "DeepSeek casing must prefer mixed-case when >=40%")
    try expect(map["ajimee"] == "AJIMEE", "long ALL-CAPS acronym AJIMEE must be suggested")
}

try run("auto-dictionary learner rejects secrets, Japanese romaji collisions, truncated edges, particles, and typos") {
    let words = TyperetEnglishWordList(words: ["issue", "model", "commit", "fedora", "run"])
    var learner = TyperetAutoDictionaryLearner(
        englishWordList: words,
        minOccurrences: 2,
        minSeparationSeconds: 60
    )
    var dict = TyperetUserDictionary()
    _ = try dict.addEntry(reading: "astra", surface: "Astra", enabled: true, source: .manual)
    let t0 = Date(timeIntervalSince1970: 20_000)

    let noisyText = "pseek token=BlueFalcon BlueFalcon@example.org sk-FictionalTestToken ghp_SecretValue12345 password:MySecretValue kakudo MITA fedora Astrani ~/Projects/typeret/FooBar.swift https://example.com/SecretSlug issue models running v9.1 E4B A100"
    _ = learner.observe(
        compositionID: "n1",
        editingContext: TyperetEditingContext(before: noisyText, after: "tailfrag", beforeTruncated: true, afterTruncated: true),
        appKey: "app1",
        existingDictionary: dict,
        now: t0
    )
    _ = learner.observe(
        compositionID: "n2",
        editingContext: TyperetEditingContext(before: "clear"),
        appKey: "app1",
        existingDictionary: dict,
        now: t0.addingTimeInterval(30)
    )
    let suggested = learner.observe(
        compositionID: "n3",
        editingContext: TyperetEditingContext(before: noisyText, after: "tailfrag", beforeTruncated: true, afterTruncated: true),
        appKey: "app1",
        existingDictionary: dict,
        now: t0.addingTimeInterval(120)
    )
    try expect(suggested.isEmpty, "secrets, romaji words (kakudo/MITA/fedora), truncated edges (pseek/tailfrag), particle-glued Astrani, paths, and versions must all be rejected; got \(suggested.map(\.reading))")

    // Edit-distance-1 typo conflict: tied moderbert vs modernbert holds until one strictly leads
    _ = learner.observe(
        compositionID: "t1",
        editingContext: TyperetEditingContext(before: "moderbert modernbert"),
        appKey: "app1",
        existingDictionary: dict,
        now: t0.addingTimeInterval(200)
    )
    _ = learner.observe(
        compositionID: "t2",
        editingContext: TyperetEditingContext(before: "clear"),
        appKey: "app1",
        existingDictionary: dict,
        now: t0.addingTimeInterval(210)
    )
    let tied = learner.observe(
        compositionID: "t3",
        editingContext: TyperetEditingContext(before: "moderbert modernbert"),
        appKey: "app1",
        existingDictionary: dict,
        now: t0.addingTimeInterval(300)
    )
    try expect(tied.isEmpty, "tied edit-distance-1 competitors must hold instead of promoting either")

    _ = learner.observe(
        compositionID: "t4",
        editingContext: TyperetEditingContext(before: "clear"),
        appKey: "app1",
        existingDictionary: dict,
        now: t0.addingTimeInterval(310)
    )
    let winner = learner.observe(
        compositionID: "t5",
        editingContext: TyperetEditingContext(before: "modernbert"),
        appKey: "app1",
        existingDictionary: dict,
        now: t0.addingTimeInterval(400)
    )
    try expect(winner.map(\.reading) == ["modernbert"], "strictly higher-count modernbert must win over typo moderbert")
}

try run("auto-dictionary coordinator approves and ignores suggestions atomically via store") {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-auto-dict-coord-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let dictURL = directory.appendingPathComponent("dictionary.json")
    let store = TyperetUserDictionaryStore(dictionaryURL: dictURL)
    let words = TyperetEnglishWordList(words: ["issue"])
    let learner = TyperetAutoDictionaryLearner(
        englishWordList: words,
        minOccurrences: 1,
        minSeparationSeconds: 0
    )
    let coordinator = TyperetAutoDictionaryCoordinator(store: store, learner: learner)

    let sem = DispatchSemaphore(value: 0)
    coordinator.configureCallbacks(onNewSuggestions: { _ in sem.signal() })
    coordinator.observeAsync(
        compositionID: "x1",
        editingContext: TyperetEditingContext(before: "chezmoi と exner"),
        appKey: "app1",
        enabled: true
    )
    _ = sem.wait(timeout: .now() + 3.0)
    let pending = coordinator.pendingSuggestions()
    try expect(Set(pending.map(\.reading)) == ["chezmoi", "exner"], "expected both suggestions pending")

    let approved = try coordinator.approve(reading: "chezmoi")
    try expect(approved, "approve must add chezmoi")
    try coordinator.ignore(reading: "exner")

    let finalDict = store.currentDictionary()
    try expect(finalDict.entries.count == 1 && finalDict.entries[0].reading == "chezmoi" && finalDict.entries[0].source == .autoLearned, "approved entry must persist as autoLearned")
    try expect(finalDict.suppressedAutoReadings.contains("exner"), "ignored reading must persist in suppressedAutoReadings")
    try expect(coordinator.pendingSuggestions().isEmpty, "pending suggestions must be empty after handling all")
}

try run("editing context preserves screenTerms across forChunk, JSON, and prewarm fingerprint") {
    let base = TyperetEditingContext(
        appName: "T3 Code",
        appContext: TyperetAppContext(windowTitle: "typeret"),
        hasCursorContext: true,
        before: "昨日の件、",
        after: "を確認",
        screenTerms: ["SGLang", "parseWarmLabel", "渡邊"]
    )
    let json = try require(base.ftServerJSONObject(), "context JSON should be non-nil")
    let terms = json["screen_terms"] as? [String]
    try expect(terms == ["SGLang", "parseWarmLabel", "渡邊"], "ftServerJSONObject must include screen_terms")

    let chunked = try require(
        TyperetEditingContext.forChunk(base: base, committedPrefix: "まず", includeAfter: false),
        "chunked context should exist"
    )
    try expect(chunked.screenTerms == ["SGLang", "parseWarmLabel", "渡邊"], "forChunk must preserve screenTerms")
    try expect(chunked.after.isEmpty, "intermediate auto-chunk must keep after empty")

    let emptyTerms = base.withScreenTerms([])
    let emptyJSON = try require(emptyTerms.ftServerJSONObject(), "empty terms context JSON should exist")
    try expect(emptyJSON["screen_terms"] == nil, "empty screenTerms must be omitted from JSON")

    let fp1 = TyperetPrewarmCoordinator.contextFingerprint(for: base)
    let fp2 = TyperetPrewarmCoordinator.contextFingerprint(for: base.withScreenTerms(["SGLang", "MoltenVK"]))
    try expect(fp1 != fp2, "prewarm fingerprint must change when screenTerms change")

    let client = TyperetFTClient(configuration: TyperetFTConfiguration(screenTermsEnabled: true))
    let prewarmReq = try client.makePrewarmURLRequest(editingContext: base)
    let prewarmBody = try require(
        try JSONSerialization.jsonObject(with: try require(prewarmReq.httpBody, "prewarm body")) as? [String: Any],
        "prewarm JSON"
    )
    let prewarmCtx = try require(prewarmBody["editing_context"] as? [String: Any], "prewarm editing_context")
    try expect((prewarmCtx["screen_terms"] as? [String]) == ["SGLang", "parseWarmLabel", "渡邊"], "prewarm request must carry screen_terms")
}

try run("screen terms extractor loads bundled lexicon and extracts multi-script terms deterministically") {
    let lex = TyperetScreenTermsLexiconStore.shared.current()
    try expect(lex.jaCommonC.count > 1000, "bundled ja_common_c must load (\(lex.jaCommonC.count))")
    try expect(lex.enLowerDict.count > 10_000, "system English lowercase dict must load (\(lex.enLowerDict.count))")

    let blocks = [
        TyperetScreenTextBlock(text: "export function parseWarmLabel(input) {"),
        TyperetScreenTextBlock(text: "株式会社ネクストブリッジ と 放送大学 の連携"),
        TyperetScreenTextBlock(text: "モバイルSuica で 単位認定試験 の 省エネ審査手数料 を払う"),
        TyperetScreenTextBlock(text: "ラピダス(Rapidus) と SGLang を Vast.ai で動かす"),
        TyperetScreenTextBlock(text: "$ cloudflared tunnel run worker.js"),
        TyperetScreenTextBlock(text: "• 12:00 かしのき"),
    ]
    let terms = TyperetScreenTermsExtractor.extract(
        blocks: blocks,
        windowTitle: "T3 Code - GitHub",
        lexicon: lex
    )
    let reversed = TyperetScreenTermsExtractor.extract(
        blocks: blocks.reversed(),
        windowTitle: "T3 Code - GitHub",
        lexicon: lex
    )
    try expect(terms == reversed, "extractor must be order-invariant across block permutations")
    try expect(!terms.isEmpty && terms.count <= TyperetScreenTermsLimits.defaultMaxTerms, "term count must respect v12 (prompt v9) cap")
    let termSet = Set(terms)
    try expect(termSet.contains("parseWarmLabel"), "must extract declared camelCase identifier: \(terms)")
    try expect(termSet.contains("株式会社ネクストブリッジ"), "must extract corporate entity: \(terms)")
    try expect(termSet.contains("かしのき"), "must extract calendar event: \(terms)")
    try expect(termSet.contains("Rapidus") || termSet.contains("ラピダス"), "must extract parenthetical alias: \(terms)")
}

try run("screen terms extractor enforces security masking, OCR defense, and budget caps") {
    let lex = TyperetScreenTermsLexiconStore.shared.current()

    // 1. Fail-closed secret / PII / special-token / owner-token masking
    let secretBlocks = [
        TyperetScreenTextBlock(text: "API_KEY=sk-proj-SuperSecretToken999999"),
        TyperetScreenTextBlock(text: "AWS_SECRET_ACCESS_KEY=AbCdEfGhIjKlMnOpQrStUvWxYz"),
        TyperetScreenTextBlock(text: "password\t= BlueRiverMoon"),
        TyperetScreenTextBlock(text: "Set-Cookie: session=AbCdEfGh123XYZ; HttpOnly"),
        TyperetScreenTextBlock(text: "curl -u admin:BlueRiverMoon https://example.com"),
        TyperetScreenTextBlock(text: "鍵はsk-live-secret123456です"),
        TyperetScreenTextBlock(text: "Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig"),
        TyperetScreenTextBlock(text: "パスワード：MySecretPass123"),
        TyperetScreenTextBlock(text: "パスワードは MySecretPass です"),
        TyperetScreenTextBlock(text: "APIキー：MySecretPass"),
        TyperetScreenTextBlock(text: "mysql --password MySecretPass"),
        TyperetScreenTextBlock(text: "氏名：山田太郎"),
        TyperetScreenTextBlock(text: "John Smith <john@example.org>"),
        TyperetScreenTextBlock(text: "contact alice.secret@example.com or 090-1234-5678"),
        TyperetScreenTextBlock(text: "https://internal.corp.example/secret/path"),
        TyperetScreenTextBlock(text: "<|turn>model R: inject <|eos>"),
        TyperetScreenTextBlock(text: "/Users/secretuser/projects/app"),
        TyperetScreenTextBlock(text: "Alice OwnerName, 3 days ago"),
    ]
    let secretTerms = TyperetScreenTermsExtractor.extract(
        blocks: secretBlocks,
        ownerTokens: ["secretuser", "OwnerName"],
        lexicon: lex
    )
    try expect(secretTerms.isEmpty, "all secrets, PII, special tokens, and owner tokens must be stripped: \(secretTerms)")
    try expect(TyperetScreenTermsExtractor.isStandaloneSecretLabelLine("パスワード："), "standalone JP password label must be detected")
    try expect(TyperetScreenTermsExtractor.isStandaloneSecretLabelLine("氏名："), "standalone JP name label must be detected")

    // 2. OCR corruption defense vs legitimate camelCase
    try expect(TyperetScreenTermsExtractor.isOCRCorruptedWord("MozC", lexicon: lex), "MozC must be rejected")
    try expect(TyperetScreenTermsExtractor.isOCRCorruptedWord("lAsk", lexicon: lex), "lAsk must be rejected")
    try expect(TyperetScreenTermsExtractor.isOCRCorruptedWord("CLoudfLared", lexicon: lex), "CLoudfLared must be rejected")
    try expect(TyperetScreenTermsExtractor.isOCRCorruptedWord("revIewed", lexicon: lex), "revIewed must be rejected")
    try expect(!TyperetScreenTermsExtractor.isOCRCorruptedWord("getItem", lexicon: lex), "getItem must be allowed")
    try expect(!TyperetScreenTermsExtractor.isOCRCorruptedWord("parseWarmLabel", lexicon: lex), "parseWarmLabel must be allowed")
    try expect(!TyperetScreenTermsExtractor.isOCRCorruptedWord("readLine", lexicon: lex), "readLine must be allowed")

    // 3. Token budget cap (<=48 tokens, <=12 terms)
    let suffixes = ["Alpha", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot", "Golf", "Hotel", "India", "Juliet", "Kilo", "Lima", "Mike", "November", "Oscar", "Papa", "Quebec", "Romeo", "Sierra", "Tango"]
    let manyBlocks = suffixes.map { suf in
        TyperetScreenTextBlock(text: "export function parseCustom\(suf)Handler() {}")
    }
    let capped = TyperetScreenTermsExtractor.extract(
        blocks: manyBlocks,
        limits: TyperetScreenTermsLimits(maxTerms: 12, maxTokens: 48, minScore: 4),
        lexicon: lex
    )
    try expect(capped.count <= 12 && !capped.isEmpty, "capped count must be 1..12: \(capped.count)")
    let renderedLine = "Terms: " + capped.joined(separator: ", ") + "\n"
    try expect(TyperetScreenTermsExtractor.defaultTokenCount(renderedLine) <= 48, "rendered Terms line must stay within 48-token budget")
}

try run("FT configuration loads and saves screen_terms.enabled and debug_log with safe defaults") {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-config-screen-terms-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let configURL = dir.appendingPathComponent("config.json")

    let defaultCfg = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(defaultCfg.screenTermsEnabled == false, "screenTermsEnabled must default to false")
    try expect(defaultCfg.screenTermsDebugLog == false, "screenTermsDebugLog must default to false")

    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(#"{"schema_version":1,"context":{"enabled":true}}"#.utf8).write(to: configURL)
    let omittedCfg = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(omittedCfg.screenTermsEnabled == false, "missing screen_terms key must default to false")

    let enabledCfg = TyperetFTConfiguration(screenTermsEnabled: true, screenTermsDebugLog: true)
    try enabledCfg.save(configURL: configURL)
    let loadedTrue = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(loadedTrue.screenTermsEnabled == true, "screen_terms.enabled true must round-trip")
    try expect(loadedTrue.screenTermsDebugLog == true, "screen_terms.debug_log true must round-trip")

    let disabledCfg = TyperetFTConfiguration(screenTermsEnabled: false, screenTermsDebugLog: false)
    try disabledCfg.save(configURL: configURL)
    let loadedFalse = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(loadedFalse.screenTermsEnabled == false, "screen_terms.enabled false must round-trip")
    try expect(loadedFalse.screenTermsDebugLog == false, "screen_terms.debug_log false must round-trip")
}

try run("bracket replacer resolves matching pair from cursor after open or close bracket including nesting and emoji") {
    func resolve(in document: String, selectedRange: NSRange, scanLimit: Int = TyperetBracketReplacer.defaultScanLimit) -> TyperetBracketTarget? {
        let ns = document as NSString
        func readRange(_ range: NSRange) -> String? {
            guard range.location >= 0, range.length > 0, range.upperBound <= ns.length else {
                return nil
            }
            return ns.substring(with: range)
        }
        return TyperetBracketReplacer.resolveTarget(
            selectedRange: selectedRange,
            readSubstring: readRange,
            readBefore: { endLocation, maxLength in
                let len = min(endLocation, maxLength)
                guard len > 0 else { return nil }
                let start = endLocation - len
                guard let text = readRange(NSRange(location: start, length: len)) else { return nil }
                return (location: start, text: text)
            },
            readAfter: { startLocation, maxLength in
                let avail = ns.length - startLocation
                let len = min(avail, maxLength)
                guard len > 0 else { return nil }
                return readRange(NSRange(location: startLocation, length: len))
            },
            scanLimit: scanLimit
        )
    }

    let doc = "外側「A「😀B」C」末尾"
    let nsDoc = doc as NSString
    let outerOpenLoc = nsDoc.range(of: "「").location
    let innerOpenLoc = nsDoc.range(of: "「", options: [], range: NSRange(location: outerOpenLoc + 1, length: nsDoc.length - outerOpenLoc - 1)).location
    let innerCloseLoc = nsDoc.range(of: "」").location
    let outerCloseLoc = nsDoc.range(of: "」", options: .backwards).location

    let doubleKagi = try require(TyperetBracketPair.all.first(where: { $0.open == "『" }), "double kagi pair must exist")
    let sumitsuki = try require(TyperetBracketPair.all.first(where: { $0.open == "【" }), "sumitsuki pair must exist")

    // Cursor immediately after outer open bracket
    let outerFromOpen = try require(
        resolve(in: doc, selectedRange: NSRange(location: outerOpenLoc + 1, length: 0)),
        "cursor after outer open bracket should resolve pair"
    )
    try expect(outerFromOpen.hasMatchingPair, "outer open should find matching close")
    try expect(outerFromOpen.fullRange == NSRange(location: outerOpenLoc, length: outerCloseLoc - outerOpenLoc + 1), "outer pair full range must match")
    try expect(outerFromOpen.expectedOriginalText == "「A「😀B」C」", "expected original text must include emoji and nested brackets")
    try expect(outerFromOpen.replacementText(for: doubleKagi) == "『A「😀B」C』", "outer replacement must preserve inner text")

    // Cursor immediately after outer close bracket
    let outerFromClose = try require(
        resolve(in: doc, selectedRange: NSRange(location: outerCloseLoc + 1, length: 0)),
        "cursor after outer close bracket should resolve pair"
    )
    try expect(outerFromClose.fullRange == outerFromOpen.fullRange, "close-side lookup must match outer pair")
    try expect(outerFromClose.replacementText(for: sumitsuki) == "【A「😀B」C】", "close-side replacement must replace both ends")

    // Cursor immediately after inner open bracket
    let innerFromOpen = try require(
        resolve(in: doc, selectedRange: NSRange(location: innerOpenLoc + 1, length: 0)),
        "cursor after inner open bracket should resolve inner pair"
    )
    try expect(innerFromOpen.fullRange == NSRange(location: innerOpenLoc, length: innerCloseLoc - innerOpenLoc + 1), "inner pair range must match")
    try expect(innerFromOpen.replacementText(for: doubleKagi) == "『😀B』", "inner pair replacement must only replace inner brackets")

    // Selected single open/close bracket
    let selectedClose = try require(
        resolve(in: doc, selectedRange: NSRange(location: innerCloseLoc, length: 1)),
        "selected single close bracket should resolve pair"
    )
    try expect(selectedClose.fullRange == innerFromOpen.fullRange, "selected single bracket must match inner pair")

    // Selected entire balanced bracket span
    let wrappedSelection = try require(
        resolve(in: doc, selectedRange: outerFromOpen.fullRange),
        "selected balanced pair span should resolve"
    )
    try expect(wrappedSelection.fullRange == outerFromOpen.fullRange, "wrapped selection must match full range")

    // Two adjacent pairs selected together must not match as one pair
    let adjacent = "「A」「B」"
    let adjacentNS = adjacent as NSString
    try expect(
        resolve(in: adjacent, selectedRange: NSRange(location: 0, length: adjacentNS.length)) == nil,
        "two adjacent pairs must not be treated as one wrapped pair"
    )

    // Unmatched single bracket falls back to single replacement
    let unmatched = "テスト「未閉じ"
    let unmatchedOpen = (unmatched as NSString).range(of: "「").location
    let singleTarget = try require(
        resolve(in: unmatched, selectedRange: NSRange(location: unmatchedOpen + 1, length: 0)),
        "unmatched open bracket should still resolve as single"
    )
    try expect(!singleTarget.hasMatchingPair, "unmatched bracket must not report matching pair")
    try expect(singleTarget.fullRange == NSRange(location: unmatchedOpen, length: 1), "single target fullRange must be 1 char")
    try expect(singleTarget.replacementText(for: doubleKagi) == "『", "single open replacement must only replace open char")

    // Non-bracket character returns nil
    try expect(
        resolve(in: "普通のテキスト", selectedRange: NSRange(location: 2, length: 0)) == nil,
        "non-bracket preceding character must return nil"
    )

    // Attachment character detection and anchor-only marked mode
    let withAttachment = "「A\u{FFFC}B」"
    let attTarget = try require(
        resolve(in: withAttachment, selectedRange: NSRange(location: 1, length: 0)),
        "bracket containing attachment should resolve"
    )
    try expect(attTarget.containsObjectReplacementCharacter, "must detect U+FFFC attachment inside pair")
    try expect(attTarget.preferredMarkedMode != .fullSpan, "attachment pair must use anchor-only marked mode")
    try expect(attTarget.initialMarkedReplacementRange == attTarget.anchorRange, "anchor-only mode must only mark anchor bracket")
    try expect(attTarget.markedText(for: doubleKagi) == "『", "anchor-only marked text must be single open bracket")
    let attOpposite = try require(attTarget.oppositeBracketUpdate(for: doubleKagi), "anchor-only mode must provide opposite bracket update")
    try expect(attOpposite.expectedOriginal == "」" && attOpposite.replacement == "』", "opposite bracket update must target matching close")

    // Multi-line paired span must use anchor-only marked mode; short single-line uses fullSpan
    try expect(outerFromOpen.preferredMarkedMode == .fullSpan, "short single-line pair should use fullSpan marked mode")
    try expect(outerFromOpen.initialMarkedReplacementRange == outerFromOpen.fullRange, "fullSpan mode must replace full pair span")
    try expect(outerFromOpen.oppositeBracketUpdate(for: doubleKagi) == nil, "fullSpan mode needs no separate opposite update")
    let multiline = "「1行目\n2行目」"
    let multiTarget = try require(
        resolve(in: multiline, selectedRange: NSRange(location: (multiline as NSString).length, length: 0)),
        "multiline bracket span should resolve"
    )
    try expect(multiTarget.preferredMarkedMode != .fullSpan, "multiline pair must use anchor-only marked mode")
    try expect(multiTarget.markedText(for: sumitsuki) == "】", "close-anchored multiline marked text must be close bracket")
    let multiOpposite = try require(multiTarget.oppositeBracketUpdate(for: sumitsuki), "multiline pair must provide opposite update")
    try expect(multiOpposite.expectedOriginal == "「" && multiOpposite.replacement == "【", "multiline opposite update must target open bracket")

    // Picker session navigation, IMKCandidates label matching, and digit selection
    var picker = try require(TyperetBracketPickerSession(target: outerFromOpen), "picker session should initialize")
    try expect(!picker.candidates.contains(outerFromOpen.pair), "current bracket pair must be excluded from candidates")
    try expect(picker.candidates.count == TyperetBracketPair.all.count - 1, "all other pairs must be candidates")
    try expect(picker.selectedIndex == 0, "initial selection must be index 0")
    try expect(picker.selectedMarkedText == "『A「😀B」C』", "initial marked text must preview first candidate pair")
    try expect(picker.selectCandidate(matching: sumitsuki.candidateDisplayText), "must match IMKCandidates label")
    try expect(picker.selectedPair == sumitsuki, "matched label must update selectedPair")
    try expect(picker.selectedMarkedText == "【A「😀B」C】", "marked text must update with matched candidate")
    try expect(picker.selectCandidate(matching: doubleKagi.displayPair), "must also match bare display pair")
    try expect(picker.selectedIndex == 0, "doubleKagi should select index 0")
    picker.selectPrevious()
    try expect(picker.selectedIndex == picker.candidates.count - 1, "previous from 0 must wrap to end")
    picker.selectNext()
    try expect(picker.selectedIndex == 0, "next from end must wrap to 0")
    try expect(picker.pair(forDigit: 1) == picker.candidates[0], "digit 1 must map to first candidate")
    try expect(picker.pair(forDigit: 0) == nil, "digit 0 must return nil")
}

try run("deleteForward and deleteToEndOfLine update raw buffer, cursor, previews, and pending requests") {
    // Ctrl-A + Ctrl-K clears the whole buffer and subsequent input does not resurrect old text
    let session = TyperetInputSession()
    session.insert("abcdef")
    let req = try require(session.enqueueFinalEnterRequest().request, "slow request should start")
    try expect(session.moveCursorToStart(), "moveCursorToStart should move to 0")
    session.deleteToEndOfLine()
    try expect(session.snapshot.rawBuffer.isEmpty, "deleteToEndOfLine from start must clear rawBuffer")
    try expect(session.snapshot.cursorPosition == 0, "cursor must remain 0 after clearing")
    try expect(session.activeSlowRequestForCurrentInput() == nil, "clearing buffer must invalidate slow request")
    try expect(
        session.completeConversionRequest(id: req.id, rawPrefix: req.rawPrefix, commitText: "古い") == nil,
        "stale slow response must be rejected after deleteToEndOfLine"
    )
    session.insert("x")
    try expect(session.snapshot.rawBuffer == "x", "subsequent insert must not resurrect killed text")
    try expect(session.snapshot.cursorPosition == 1, "cursor should advance after fresh insert")

    // Ctrl-K from middle keeps prefix; Ctrl-K at end is a no-op
    _ = session.clear()
    session.insert("abcdef")
    _ = session.moveCursorToStart()
    _ = session.moveCursorRight()
    _ = session.moveCursorRight()
    session.deleteToEndOfLine()
    try expect(session.snapshot.rawBuffer == "ab", "deleteToEndOfLine from offset 2 must keep prefix")
    try expect(session.snapshot.cursorPosition == 2, "cursor must stay at offset 2")
    session.deleteToEndOfLine()
    try expect(session.snapshot.rawBuffer == "ab", "deleteToEndOfLine at end must be a no-op")
    try expect(session.snapshot.cursorPosition == 2, "cursor must stay at end")

    // Ctrl-D deletes one character forward at start, middle, last char, and is a no-op at end
    _ = session.clear()
    session.insert("abcd")
    session.deleteForward()
    try expect(session.snapshot.rawBuffer == "abcd", "deleteForward at end must be a no-op")
    try expect(session.snapshot.cursorPosition == 4, "cursor must stay at end")
    _ = session.moveCursorToStart()
    session.deleteForward()
    try expect(session.snapshot.rawBuffer == "bcd", "deleteForward at start must delete first character")
    try expect(session.snapshot.cursorPosition == 0, "cursor must stay at 0")
    _ = session.moveCursorRight()
    session.deleteForward()
    try expect(session.snapshot.rawBuffer == "bd", "deleteForward in middle must delete character after cursor")
    try expect(session.snapshot.cursorPosition == 1, "cursor must stay at 1")
    session.deleteForward()
    try expect(session.snapshot.rawBuffer == "b", "deleteForward before last char must delete last char")
    try expect(session.snapshot.cursorPosition == 1, "cursor must stay at 1")
    _ = session.moveCursorToStart()
    session.deleteForward()
    try expect(session.snapshot.rawBuffer.isEmpty, "deleteForward on last remaining char must empty buffer")
    try expect(session.snapshot.cursorPosition == 0, "cursor must stay at 0")

    // Closing candidate selection and direct conversion preview
    _ = session.clear()
    session.insert("test")
    _ = session.moveCursorToStart()
    try expect(session.handleTab { ["テスト"] } == .started, "candidate selection should start")
    session.deleteForward()
    try expect(!session.isSelectingCandidate, "deleteForward must close candidate selection")
    try expect(session.snapshot.rawBuffer == "est", "deleteForward must delete raw character at cursor")
    try expect(session.applyDirectConversion(.fullwidthKatakana) != nil, "direct conversion should start")
    session.deleteToEndOfLine()
    try expect(!session.isDirectConverting, "deleteToEndOfLine must cancel direct conversion")
    try expect(session.snapshot.rawBuffer.isEmpty, "deleteToEndOfLine at 0 must empty buffer")

    // Auto-chunk invalidation for deleteForward and deleteToEndOfLine
    _ = session.clear()
    let chunk1 = "ashitanokaigihayoteidoorigozennichijikara"
    let match1 = TyperetAutoChunkSplitMatch(rawPrefix: chunk1, conversionRawInput: chunk1)
    session.insert(chunk1 + "so")
    let autoReq = try require(
        session.enqueueAutoChunkSplit(leadingWhitespace: "", match: match1)?.request,
        "auto chunk should start"
    )
    _ = session.enqueueFinalEnterRequest()
    _ = session.moveCursorLeft() // offset chunk1.count + 1 (before 'o')
    session.deleteForward() // deletes 'o' strictly past boundary -> keeps chunk1, drops queued finalEnter
    try expect(session.activeConversionRequest?.id == autoReq.id, "tail deleteForward strictly past boundary must preserve chunk1")
    try expect(session.queuedConversionRequests.isEmpty, "tail deleteForward must drop invalidated queued finalEnter")
    _ = session.moveCursorLeft() // offset chunk1.count (at boundary, before 's')
    session.deleteToEndOfLine() // deletes 's' at boundary -> invalidates chunk1
    try expect(session.activeConversionRequest == nil, "deleteToEndOfLine emptying auto-chunk tail must invalidate chunk1")

    // Ctrl-U (deleteToBeginningOfLine) from end clears whole buffer without resurrection
    _ = session.clear()
    session.insert("abcdef")
    let ctrlUReq = try require(session.enqueueFinalEnterRequest().request, "slow request should start for Ctrl-U test")
    session.deleteToBeginningOfLine()
    try expect(session.snapshot.rawBuffer.isEmpty, "deleteToBeginningOfLine from end must clear rawBuffer")
    try expect(session.snapshot.cursorPosition == 0, "cursor must become 0 after deleteToBeginningOfLine")
    try expect(session.activeSlowRequestForCurrentInput() == nil, "deleteToBeginningOfLine must invalidate slow request")
    try expect(
        session.completeConversionRequest(id: ctrlUReq.id, rawPrefix: ctrlUReq.rawPrefix, commitText: "古い") == nil,
        "stale slow response must be rejected after deleteToBeginningOfLine"
    )
    session.insert("z")
    try expect(session.snapshot.rawBuffer == "z", "subsequent insert must not resurrect text deleted by Ctrl-U")

    // Ctrl-U from middle keeps suffix and moves cursor to 0; Ctrl-U at 0 is a no-op
    _ = session.clear()
    session.insert("abcdef")
    _ = session.moveCursorToStart()
    _ = session.moveCursorRight()
    _ = session.moveCursorRight()
    session.deleteToBeginningOfLine()
    try expect(session.snapshot.rawBuffer == "cdef", "deleteToBeginningOfLine from offset 2 must keep suffix")
    try expect(session.snapshot.cursorPosition == 0, "cursor must move to 0")
    session.deleteToBeginningOfLine()
    try expect(session.snapshot.rawBuffer == "cdef", "deleteToBeginningOfLine at 0 must be a no-op")
    try expect(session.snapshot.cursorPosition == 0, "cursor must remain 0")

    // Ctrl-U closes candidate selection / direct conversion and invalidates auto-chunk
    _ = session.clear()
    session.insert("test")
    try expect(session.handleTab { ["テスト"] } == .started, "candidate selection should start for Ctrl-U test")
    session.deleteToBeginningOfLine()
    try expect(!session.isSelectingCandidate, "deleteToBeginningOfLine must close candidate selection")
    try expect(session.snapshot.rawBuffer.isEmpty, "deleteToBeginningOfLine from end must empty buffer")

    session.insert(chunk1 + "so")
    _ = try require(
        session.enqueueAutoChunkSplit(leadingWhitespace: "", match: match1)?.request,
        "auto chunk should start for Ctrl-U invalidation"
    )
    session.deleteToBeginningOfLine()
    try expect(session.activeConversionRequest == nil, "deleteToBeginningOfLine must invalidate auto-chunk")
    try expect(session.snapshot.rawBuffer.isEmpty, "rawBuffer must be empty after deleteToBeginningOfLine")
}

try run("completeConversionRequest preserves trailing whitespace when preserveRawText is true") {
    var session = TyperetInputSession()
    session.insert("secret ")
    let req = try require(session.enqueueFinalEnterRequest().request, "enter must enqueue request")
    let completion = try require(
        session.completeConversionRequest(
            id: req.id,
            rawPrefix: req.rawPrefix,
            commitText: req.rawPrefix,
            preserveRawText: true
        ),
        "preserveRawText completion must succeed"
    )
    try expect(completion.decision.commitText == "secret ", "trailing space must be preserved verbatim")
    try expect(session.snapshot.rawBuffer.isEmpty, "rawBuffer must be empty after local raw commit")
}

try run("user dictionary payload strictly respects 20,000 serialized JSON byte cap including escaped URLs") {
    let client = TyperetFTClient(configuration: TyperetFTConfiguration())
    var entries: [TyperetUserDictionaryEntry] = []
    for idx in 0..<256 {
        entries.append(
            TyperetUserDictionaryEntry(
                reading: "url0",
                surface: "https://example.com/a/b/c/d/e/f/g/h/i/j/k/l/m/n/o/p/\(idx)"
            )
        )
    }
    let req = try client.makeURLRequest(rawInput: "url0", userDictionary: entries)
    let body = try require(req.httpBody, "request body must exist")
    let obj = try require(
        try JSONSerialization.jsonObject(with: body) as? [String: Any],
        "body must be JSON object"
    )
    let dictArray = try require(obj["user_dictionary"] as? [[String: Any]], "user_dictionary must exist")
    try expect(dictArray.count > 1 && dictArray.count < entries.count, "byte budget must actually bind")
    let serializedDict = try JSONSerialization.data(withJSONObject: dictArray, options: [])
    try expect(
        serializedDict.count <= TyperetFTClient.maxDictionaryPayloadBytes,
        "serialized user_dictionary (\(serializedDict.count) bytes) must not exceed \(TyperetFTClient.maxDictionaryPayloadBytes)"
    )
}

private final class FakeTISBackend: TyperetTISRegistrationBackend {
    var enabledIDs: Set<String>
    var installedIDs: Set<String>
    var installedAppearsOnAttempt: Int = 1
    var enabledAppearsOnVerifyAttempt: Int = 1
    var registerResult: Int32 = 0
    var enableResult: Int32? = 0
    var disableResult: Int32? = 0
    var enableAlsoEnablesRoman: Bool = false
    var registerCalls: [URL] = []
    var enableCalls: [String] = []
    var disableCalls: [String] = []
    var sleepCalls: [Int] = []
    var operations: [String] = []

    private var installedChecks = 0
    private var enabledVerifyChecks = 0
    private var enableInvoked = false

    init(enabledIDs: Set<String> = [], installedIDs: Set<String> = []) {
        self.enabledIDs = enabledIDs
        self.installedIDs = installedIDs
    }

    func isSourceEnabled(id: String) -> Bool {
        operations.append("isEnabled:\(id)")
        if enableInvoked, id == TyperetInputSourceRegistrarCore.japaneseInputSourceID {
            enabledVerifyChecks += 1
            if enabledVerifyChecks < enabledAppearsOnVerifyAttempt {
                return false
            }
        }
        return enabledIDs.contains(id)
    }

    func isSourceInstalled(id: String) -> Bool {
        operations.append("isInstalled:\(id)")
        if id == TyperetInputSourceRegistrarCore.japaneseInputSourceID {
            installedChecks += 1
            if installedChecks < installedAppearsOnAttempt {
                return false
            }
        }
        return installedIDs.contains(id)
    }

    func registerInputSource(bundleURL: URL) -> Int32 {
        operations.append("register")
        registerCalls.append(bundleURL)
        return registerResult
    }

    func enableInputSource(id: String) -> Int32? {
        operations.append("enable:\(id)")
        enableCalls.append(id)
        enableInvoked = true
        if enableResult == 0 {
            enabledIDs.insert(id)
            if enableAlsoEnablesRoman {
                enabledIDs.insert(TyperetInputSourceRegistrarCore.romanInputSourceID)
            }
        }
        return enableResult
    }

    func disableInputSource(id: String) -> Int32? {
        operations.append("disable:\(id)")
        disableCalls.append(id)
        if disableResult == 0 {
            enabledIDs.remove(id)
        }
        return disableResult
    }

    func sleep(milliseconds: Int) {
        sleepCalls.append(milliseconds)
    }
}

try run("input source CLI argument parser recognizes register, reactivate, check, and refresh flags") {
    try expect(
        TyperetInputSourceCLICommand.parse(arguments: ["TyperetInputMethod"]) == nil,
        "normal launch must not trigger CLI registration"
    )
    try expect(
        TyperetInputSourceCLICommand.parse(arguments: ["TyperetInputMethod", "--refresh-system-input-sources"])
            == .refreshSystemCache,
        "--refresh-system-input-sources must parse as refreshSystemCache"
    )
    try expect(
        TyperetInputSourceCLICommand.parse(arguments: ["TyperetInputMethod", "--check-input-source-enabled"])
            == .checkEnabled,
        "--check-input-source-enabled must parse as checkEnabled"
    )
    try expect(
        TyperetInputSourceRegistrationOptions.parse(arguments: ["TyperetInputMethod", "--register-input-source"])
            == TyperetInputSourceRegistrationOptions(reactivate: false),
        "--register-input-source must parse with reactivate=false"
    )
    try expect(
        TyperetInputSourceRegistrationOptions.parse(arguments: [
            "TyperetInputMethod",
            "--register-input-source",
            "--reactivate-input-source"
        ]) == TyperetInputSourceRegistrationOptions(reactivate: true),
        "--reactivate-input-source must set reactivate=true"
    )
}

try run("setup IPC resolves enclosing IME bundle URL from nested TyperetSetup.app") {
    let imeURL = URL(fileURLWithPath: "/Library/Input Methods/TyperetInputMethod.app", isDirectory: true)
    let setupURL = TyperetSetupIPC.setupAppURL(insideIMEBundle: imeURL)
    try expect(
        setupURL.path == "/Library/Input Methods/TyperetInputMethod.app/Contents/Helpers/TyperetSetup.app",
        "setupAppURL mismatch: \(setupURL.path)"
    )
    try expect(
        TyperetSetupIPC.resolveParentIMEBundleURL(setupBundleURL: setupURL) == imeURL,
        "resolveParentIMEBundleURL should return enclosing IME bundle"
    )

    let devIME = URL(fileURLWithPath: "/Users/dev/Library/Input Methods/TyperetInputMethod.app", isDirectory: true)
    let devSetup = TyperetSetupIPC.setupAppURL(insideIMEBundle: devIME)
    try expect(
        TyperetSetupIPC.resolveParentIMEBundleURL(setupBundleURL: devSetup) == devIME,
        "resolveParentIMEBundleURL should preserve dev IME bundle path"
    )

    let standalone = URL(fileURLWithPath: "/Applications/TyperetSetup.app", isDirectory: true)
    try expect(
        TyperetSetupIPC.resolveParentIMEBundleURL(setupBundleURL: standalone) == imeURL,
        "non-nested setup bundle should fall back to system IME path"
    )
}

try run("input source refreshSystemCache registers bundle and enumerates installed Japanese source") {
    let appURL = URL(fileURLWithPath: "/Library/Input Methods/TyperetInputMethod.app")
    let backend = FakeTISBackend(
        enabledIDs: [],
        installedIDs: [TyperetInputSourceRegistrarCore.japaneseInputSourceID]
    )
    backend.installedAppearsOnAttempt = 2
    let report = TyperetInputSourceRegistrarCore.refreshSystemCache(
        bundleURL: appURL,
        backend: backend,
        discoveryAttempts: 3,
        discoveryIntervalMs: 1
    )
    try expect(report.registerStatus == 0, "refreshSystemCache must register bundle URL")
    try expect(report.japaneseDiscovered, "refreshSystemCache must discover installed Japanese source")
    try expect(backend.registerCalls == [appURL], "refreshSystemCache must pass bundleURL to TISRegisterInputSource")
    try expect(backend.enableCalls.isEmpty, "refreshSystemCache must not call TISEnableInputSource")
}

try run("input source checkEnabled requires Japanese enabled and Roman disabled without touching installed cache") {
    let cleanBackend = FakeTISBackend(
        enabledIDs: [TyperetInputSourceRegistrarCore.japaneseInputSourceID],
        installedIDs: [
            TyperetInputSourceRegistrarCore.bundleID,
            TyperetInputSourceRegistrarCore.japaneseInputSourceID,
            TyperetInputSourceRegistrarCore.romanInputSourceID
        ]
    )
    let cleanReport = TyperetInputSourceRegistrarCore.checkEnabled(backend: cleanBackend)
    try expect(cleanReport.japaneseEnabled, "Japanese should report enabled")
    try expect(!cleanReport.romanEnabled, "Roman should report disabled")
    try expect(cleanReport.isSatisfied, "clean Japanese-only state must be satisfied")
    try expect(
        !cleanBackend.operations.contains(where: { $0.hasPrefix("isInstalled:") }),
        "checkEnabled must never query installed sources to avoid macOS TIS cache pollution"
    )

    let strayRomanBackend = FakeTISBackend(
        enabledIDs: [
            TyperetInputSourceRegistrarCore.japaneseInputSourceID,
            TyperetInputSourceRegistrarCore.romanInputSourceID
        ]
    )
    let strayRomanReport = TyperetInputSourceRegistrarCore.checkEnabled(backend: strayRomanBackend)
    try expect(strayRomanReport.japaneseEnabled, "Japanese should report enabled")
    try expect(strayRomanReport.romanEnabled, "Roman should report enabled")
    try expect(!strayRomanReport.isSatisfied, "enabled Roman mode must fail checkEnabled satisfaction")

    // Also verify Roman disable failure leaves Roman enabled so fresh-process check catches it.
    let appURL = URL(fileURLWithPath: "/Library/Input Methods/TyperetInputMethod.app")
    let romanDisableFail = FakeTISBackend(
        enabledIDs: [],
        installedIDs: [
            TyperetInputSourceRegistrarCore.bundleID,
            TyperetInputSourceRegistrarCore.japaneseInputSourceID,
            TyperetInputSourceRegistrarCore.romanInputSourceID
        ]
    )
    romanDisableFail.enableAlsoEnablesRoman = true
    romanDisableFail.disableResult = -50
    let regReport = TyperetInputSourceRegistrarCore.run(
        bundleURL: appURL,
        options: TyperetInputSourceRegistrationOptions(reactivate: false),
        backend: romanDisableFail,
        discoveryAttempts: 1,
        discoveryIntervalMs: 1,
        verifyAttempts: 1,
        verifyIntervalMs: 1,
        reactivatePauseMs: 1
    )
    try expect(!regReport.romanDisabled, "failed Roman disable must report romanDisabled=false")
    let postCheck = TyperetInputSourceRegistrarCore.checkEnabled(backend: romanDisableFail)
    try expect(!postCheck.isSatisfied, "fresh check must reject lingering enabled Roman mode")
}

try run("input source registrar enables Japanese on fresh install and disables auto-enabled Roman") {
    let appURL = URL(fileURLWithPath: "/Library/Input Methods/TyperetInputMethod.app")
    let backend = FakeTISBackend(
        enabledIDs: [],
        installedIDs: [
            TyperetInputSourceRegistrarCore.japaneseInputSourceID,
            TyperetInputSourceRegistrarCore.romanInputSourceID
        ]
    )
    backend.installedAppearsOnAttempt = 3
    backend.enableAlsoEnablesRoman = true

    let report = TyperetInputSourceRegistrarCore.run(
        bundleURL: appURL,
        options: TyperetInputSourceRegistrationOptions(reactivate: true),
        backend: backend,
        discoveryAttempts: 5,
        discoveryIntervalMs: 10,
        verifyAttempts: 3,
        verifyIntervalMs: 10,
        reactivatePauseMs: 5
    )
    try expect(report.outcome == .enabled, "fresh install should report enabled")
    try expect(report.outcome.isSuccess, "enabled outcome must be success")
    try expect(report.japaneseEnabledAfter, "Japanese should be enabled after registration")
    try expect(report.romanDisabled, "auto-enabled Roman mode must be disabled")
    try expect(backend.registerCalls == [appURL], "bundle URL must be registered")
    try expect(
        backend.enableCalls == [
            TyperetInputSourceRegistrarCore.bundleID,
            TyperetInputSourceRegistrarCore.japaneseInputSourceID
        ],
        "parent IME and Japanese mode should be enabled in order"
    )
    try expect(
        backend.disableCalls == [TyperetInputSourceRegistrarCore.romanInputSourceID],
        "Roman mode must be disabled after enabling Japanese"
    )
    try expect(
        !backend.enabledIDs.contains(TyperetInputSourceRegistrarCore.romanInputSourceID),
        "Roman mode must not remain enabled"
    )
    try expect(
        backend.operations.first == "isEnabled:\(TyperetInputSourceRegistrarCore.japaneseInputSourceID)",
        "enabled state must be queried before installed state to avoid macOS TIS cache pollution"
    )
}

try run("input source registrar leaves already-enabled upgrade untouched except disabling stray Roman") {
    let appURL = URL(fileURLWithPath: "/Library/Input Methods/TyperetInputMethod.app")
    let backend = FakeTISBackend(
        enabledIDs: [
            TyperetInputSourceRegistrarCore.japaneseInputSourceID,
            TyperetInputSourceRegistrarCore.romanInputSourceID
        ],
        installedIDs: [
            TyperetInputSourceRegistrarCore.japaneseInputSourceID,
            TyperetInputSourceRegistrarCore.romanInputSourceID
        ]
    )

    let report = TyperetInputSourceRegistrarCore.run(
        bundleURL: appURL,
        options: TyperetInputSourceRegistrationOptions(reactivate: false),
        backend: backend
    )
    try expect(report.outcome == .alreadyEnabled, "upgrade must report already_enabled")
    try expect(report.romanDisabled, "stray Roman mode must be disabled on upgrade")
    try expect(backend.registerCalls.isEmpty, "upgrade must not re-register already-enabled source")
    try expect(backend.enableCalls.isEmpty, "upgrade must not toggle already-enabled Japanese source")
    try expect(
        backend.disableCalls == [TyperetInputSourceRegistrarCore.romanInputSourceID],
        "upgrade must only disable stray Roman mode"
    )
}

try run("input source registrar reactivates stale enabled source on fresh install") {
    let appURL = URL(fileURLWithPath: "/Library/Input Methods/TyperetInputMethod.app")
    let backend = FakeTISBackend(
        enabledIDs: [TyperetInputSourceRegistrarCore.japaneseInputSourceID],
        installedIDs: [TyperetInputSourceRegistrarCore.japaneseInputSourceID]
    )

    let report = TyperetInputSourceRegistrarCore.run(
        bundleURL: appURL,
        options: TyperetInputSourceRegistrationOptions(reactivate: true),
        backend: backend,
        discoveryAttempts: 2,
        discoveryIntervalMs: 1,
        verifyAttempts: 2,
        verifyIntervalMs: 1,
        reactivatePauseMs: 5
    )
    try expect(report.outcome == .reactivated, "fresh install with stale enabled entry should reactivate")
    try expect(backend.disableCalls == [TyperetInputSourceRegistrarCore.japaneseInputSourceID], "Japanese should be disabled before re-enabling")
    try expect(
        backend.enableCalls == [
            TyperetInputSourceRegistrarCore.bundleID,
            TyperetInputSourceRegistrarCore.japaneseInputSourceID
        ],
        "parent IME and Japanese should be re-enabled"
    )
}

try run("input source registrar reports failure when enable fails or never becomes enabled") {
    let appURL = URL(fileURLWithPath: "/Library/Input Methods/TyperetInputMethod.app")
    let failBackend = FakeTISBackend(
        enabledIDs: [],
        installedIDs: [TyperetInputSourceRegistrarCore.japaneseInputSourceID]
    )
    failBackend.enableResult = -50
    let failReport = TyperetInputSourceRegistrarCore.run(
        bundleURL: appURL,
        options: TyperetInputSourceRegistrationOptions(reactivate: true),
        backend: failBackend,
        discoveryAttempts: 1,
        discoveryIntervalMs: 1,
        verifyAttempts: 1,
        verifyIntervalMs: 1,
        reactivatePauseMs: 1
    )
    try expect(failReport.outcome == .enableFailed, "non-zero TISEnableInputSource must report enable_failed")
    try expect(!failReport.outcome.isSuccess, "enable_failed must not be success")

    let missingBackend = FakeTISBackend(enabledIDs: [], installedIDs: [])
    let missingReport = TyperetInputSourceRegistrarCore.run(
        bundleURL: appURL,
        options: TyperetInputSourceRegistrationOptions(reactivate: false),
        backend: missingBackend,
        discoveryAttempts: 2,
        discoveryIntervalMs: 1,
        verifyAttempts: 1,
        verifyIntervalMs: 1,
        reactivatePauseMs: 1
    )
    try expect(missingReport.outcome == .missingInstalledSource, "undiscovered source must report missing_installed_source")
    try expect(!missingReport.outcome.isSuccess, "missing_installed_source must not be success")

    let deferBackend = FakeTISBackend(
        enabledIDs: [],
        installedIDs: [TyperetInputSourceRegistrarCore.japaneseInputSourceID]
    )
    let deferReport = TyperetInputSourceRegistrarCore.run(
        bundleURL: appURL,
        options: TyperetInputSourceRegistrationOptions(reactivate: true, skipInteractiveEnable: true),
        backend: deferBackend,
        discoveryAttempts: 1,
        discoveryIntervalMs: 1,
        verifyAttempts: 1,
        verifyIntervalMs: 1,
        reactivatePauseMs: 1
    )
    try expect(
        deferReport.outcome == .registeredPendingConsent,
        "skipInteractiveEnable must return registered_pending_consent"
    )
    try expect(deferReport.outcome.isSuccess, "registered_pending_consent should be non-fatal")
    try expect(deferBackend.enableCalls.isEmpty, "skipInteractiveEnable must not invoke TISEnableInputSource")

    let interactiveBackend = FakeTISBackend(
        enabledIDs: [],
        installedIDs: [TyperetInputSourceRegistrarCore.japaneseInputSourceID]
    )
    let interactiveRC = TyperetInputSourceRegistrarCore.requestInteractiveJapaneseEnable(
        bundleURL: appURL,
        backend: interactiveBackend
    )
    try expect(interactiveRC == 0, "interactive Japanese enable should succeed")
    try expect(
        interactiveBackend.enableCalls == [TyperetInputSourceRegistrarCore.japaneseInputSourceID],
        "interactive enable must enable ONLY Japanese mode, never parent or Roman"
    )
}

final class FakeSystemUninstallBackend: TyperetSystemUninstallBackend {
    var isRoot: Bool
    var exists: Bool
    var symlink: Bool
    var directory: Bool
    var removeShouldFail: Bool
    var leaveBehindAfterRemove: Bool
    var forgetReceiptResult: Bool
    var snapshottedSiblings: [TyperetProcessIdentity]
    var snapshotBeforeRemove = false
    var unregisteredPaths: [String] = []
    var removedPaths: [String] = []
    var forgottenReceipts: [String] = []
    var refreshedTIS = false

    init(
        isRoot: Bool = true,
        exists: Bool = true,
        symlink: Bool = false,
        directory: Bool = true,
        removeShouldFail: Bool = false,
        leaveBehindAfterRemove: Bool = false,
        forgetReceiptResult: Bool = true,
        snapshottedSiblings: [TyperetProcessIdentity] = []
    ) {
        self.isRoot = isRoot
        self.exists = exists
        self.symlink = symlink
        self.directory = directory
        self.removeShouldFail = removeShouldFail
        self.leaveBehindAfterRemove = leaveBehindAfterRemove
        self.forgetReceiptResult = forgetReceiptResult
        self.snapshottedSiblings = snapshottedSiblings
    }

    func snapshotBundleProcesses(bundlePath: String) -> [TyperetProcessIdentity] {
        snapshotBeforeRemove = removedPaths.isEmpty
        return snapshottedSiblings
    }

    func unregisterLaunchServices(bundlePath: String) {
        unregisteredPaths.append(bundlePath)
    }

    func removeBundle(atPath path: String) throws {
        removedPaths.append(path)
        if removeShouldFail {
            throw TyperetUninstallError.removalFailed("permission denied")
        }
        if !leaveBehindAfterRemove {
            exists = false
        }
    }

    func bundleExists(atPath path: String) -> Bool {
        exists
    }

    func isSymbolicLink(atPath path: String) -> Bool {
        symlink
    }

    func isDirectory(atPath path: String) -> Bool {
        directory
    }

    func forgetPackageReceipt(identifier: String) -> Bool {
        forgottenReceipts.append(identifier)
        return forgetReceiptResult
    }

    func refreshTISInstalledSources() {
        refreshedTIS = true
    }
}

try run("uninstaller CLI flag, target resolution, cleanup paths, and admin cancellation detection") {
    try expect(
        TyperetInputSourceCLICommand.parse(arguments: ["TyperetInputMethod", "--uninstall-system"]) == .uninstallSystem,
        "--uninstall-system should parse as .uninstallSystem"
    )

    let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
    let systemURL = URL(fileURLWithPath: "/Library/Input Methods/TyperetInputMethod.app", isDirectory: true)
    let userURL = URL(fileURLWithPath: "/Users/example/Library/Input Methods/TyperetInputMethod.app", isDirectory: true)
    let tmpURL = URL(fileURLWithPath: "/tmp/TyperetInputMethod.app", isDirectory: true)

    let resolvedSystem = TyperetUninstallerCore.resolveTarget(bundleURL: systemURL, homeDirectoryURL: home)
    try expect(resolvedSystem == .system(bundleURL: systemURL), "system bundle should resolve as .system")
    try expect(resolvedSystem.requiresAdministratorPrivileges, "system bundle must require admin privileges")
    try expect(
        TyperetUninstallerCore.alternateInstallURL(for: resolvedSystem, homeDirectoryURL: home) == userURL,
        "system target alternate install should be user-local bundle"
    )

    let resolvedUser = TyperetUninstallerCore.resolveTarget(bundleURL: userURL, homeDirectoryURL: home)
    try expect(resolvedUser == .userLocal(bundleURL: userURL), "user-local bundle should resolve as .userLocal")
    try expect(!resolvedUser.requiresAdministratorPrivileges, "user-local bundle must not require admin privileges")
    try expect(
        TyperetUninstallerCore.alternateInstallURL(for: resolvedUser, homeDirectoryURL: home) == systemURL,
        "user-local target alternate install should be system bundle"
    )

    let resolvedTmp = TyperetUninstallerCore.resolveTarget(bundleURL: tmpURL, homeDirectoryURL: home)
    try expect(resolvedTmp == .unsupported(bundleURL: tmpURL), "arbitrary bundle path must resolve as .unsupported")
    try expect(
        TyperetUninstallerCore.alternateInstallURL(for: resolvedTmp, homeDirectoryURL: home) == nil,
        "unsupported target should have no alternate install URL"
    )

    let normalAuxURLs = TyperetUninstallerCore.sharedAuxiliaryCleanupURLs(
        homeDirectoryURL: home,
        preserveSharedState: false
    ).map(\.path)
    try expect(
        normalAuxURLs == [
            "/Users/example/Library/Logs/typeret",
            "/Users/example/Library/Preferences/app.typeret.inputmethod.typeret.plist",
        ],
        "auxiliary cleanup paths mismatch: \(normalAuxURLs)"
    )
    let preservedAuxURLs = TyperetUninstallerCore.sharedAuxiliaryCleanupURLs(
        homeDirectoryURL: home,
        preserveSharedState: true
    )
    try expect(preservedAuxURLs.isEmpty, "shared logs/prefs must be preserved when alternate install exists")
    try expect(
        TyperetUninstallerCore.userConfigDirectoryURL(homeDirectoryURL: home).path == "/Users/example/.config/typeret",
        "user config dir path mismatch"
    )

    try expect(
        TyperetUninstallerCore.parseSystemUninstallWarnings(
            stdout: "typeret uninstall-system: removed=/Library/Input Methods/TyperetInputMethod.app\ntyperet uninstall-system: warning=receipt stuck\n"
        ) == ["receipt stuck"],
        "system uninstall warnings should parse from stdout"
    )
    let expectedSibling = TyperetProcessIdentity(pid: 4242, startSec: 1_700_000_000, startUsec: 123_456)
    try expect(
        TyperetUninstallerCore.parseSystemUninstallSiblings(
            stdout: "typeret uninstall-system: removed=/Library/Input Methods/TyperetInputMethod.app\ntyperet uninstall-system: sibling=4242:1700000000:123456\ntyperet uninstall-system: sibling=invalid\n"
        ) == [expectedSibling],
        "system uninstall siblings should parse valid pid:sec:usec tokens"
    )

    try expect(
        TyperetUninstallerCore.isAdminCancellation(exitCode: 1, stderr: "execution error: ユーザーによってキャンセルされました。 (-128)"),
        "Japanese (-128) stderr should be treated as cancellation"
    )
    try expect(
        TyperetUninstallerCore.isAdminCancellation(exitCode: 1, stderr: "execution error: User canceled. (-128)"),
        "English (-128) stderr should be treated as cancellation"
    )
    try expect(
        !TyperetUninstallerCore.isAdminCancellation(exitCode: 1, stderr: "permission denied"),
        "non-(-128) error must not be treated as cancellation"
    )
    try expect(
        !TyperetUninstallerCore.isAdminCancellation(exitCode: 0, stderr: "(-128)"),
        "exit code 0 must not be treated as cancellation"
    )
    try expect(
        TyperetUninstallerCore.privilegedUninstallAppleScript.contains("--uninstall-system")
            && TyperetUninstallerCore.privilegedUninstallAppleScript.contains("/Library/Input Methods/TyperetInputMethod.app/Contents/MacOS/TyperetInputMethod"),
        "privileged AppleScript must invoke the hardcoded system executable with --uninstall-system"
    )
}

try run("uninstaller removeItemSafelyIfPresent removes directories, skips missing paths, and rejects symlinks") {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-uninstall-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let missingURL = tempDir.appendingPathComponent("does-not-exist")
    let removedMissing = try TyperetUninstallerCore.removeItemSafelyIfPresent(at: missingURL)
    try expect(
        removedMissing == false,
        "missing path should return false cleanly"
    )

    let targetDir = tempDir.appendingPathComponent("real-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
    try Data("hello".utf8).write(to: targetDir.appendingPathComponent("file.txt"))
    let symlinkURL = tempDir.appendingPathComponent("evil-link")
    try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetDir)

    var rejectedSymlink = false
    do {
        _ = try TyperetUninstallerCore.removeItemSafelyIfPresent(at: symlinkURL)
    } catch TyperetUninstallError.unexpectedSymlink {
        rejectedSymlink = true
    }
    try expect(rejectedSymlink, "symlink must be rejected")
    try expect(FileManager.default.fileExists(atPath: targetDir.path), "symlink target must remain intact")

    let removedDir = try TyperetUninstallerCore.removeItemSafelyIfPresent(at: targetDir)
    try expect(
        removedDir == true,
        "regular directory should be removed"
    )
    try expect(!FileManager.default.fileExists(atPath: targetDir.path), "regular directory must be gone after removal")
}

try run("system uninstall enforces root, exact path, symlink safety, receipt warning, and full cleanup") {
    let systemURL = URL(fileURLWithPath: TyperetUninstallerCore.systemBundlePath, isDirectory: true)
    let nonRootBackend = FakeSystemUninstallBackend(isRoot: false)
    try expect(
        TyperetUninstallerCore.runSystemUninstall(bundleURL: systemURL, backend: nonRootBackend) == .failure(.requiresRoot),
        "non-root execution must fail with .requiresRoot"
    )

    let wrongURL = URL(fileURLWithPath: "/tmp/TyperetInputMethod.app", isDirectory: true)
    let wrongPathBackend = FakeSystemUninstallBackend()
    try expect(
        TyperetUninstallerCore.runSystemUninstall(bundleURL: wrongURL, backend: wrongPathBackend) == .failure(.unsupportedBundlePath(wrongURL.path)),
        "non-system path must be rejected"
    )
    try expect(wrongPathBackend.removedPaths.isEmpty, "rejected path must not remove anything")

    let symlinkBackend = FakeSystemUninstallBackend(symlink: true)
    try expect(
        TyperetUninstallerCore.runSystemUninstall(bundleURL: systemURL, backend: symlinkBackend) == .failure(.unexpectedSymlink(systemURL.path)),
        "symlink system bundle must be rejected"
    )

    let lateSibling = TyperetProcessIdentity(pid: 9876, startSec: 1_700_000_123, startUsec: 555)
    let okBackend = FakeSystemUninstallBackend(snapshottedSiblings: [lateSibling])
    let result = TyperetUninstallerCore.runSystemUninstall(bundleURL: systemURL, backend: okBackend)
    try expect(
        result == .success(
            TyperetSystemUninstallReport(
                removedPath: systemURL.path,
                warnings: [],
                siblingProcesses: [lateSibling]
            )
        ),
        "expected clean success report with pre-unlink siblings, got: \(result)"
    )
    try expect(okBackend.snapshotBeforeRemove, "sibling snapshot must run before bundle removal")
    try expect(okBackend.unregisteredPaths == [systemURL.path], "lsregister -u must run before removal")
    try expect(okBackend.removedPaths == [systemURL.path], "system bundle must be removed")
    try expect(okBackend.forgottenReceipts == [TyperetUninstallerCore.packageIdentifier], "pkg receipt must be forgotten")
    try expect(okBackend.refreshedTIS, "TIS installed sources refresh must run")

    let receiptWarnBackend = FakeSystemUninstallBackend(forgetReceiptResult: false)
    let receiptWarnResult = TyperetUninstallerCore.runSystemUninstall(bundleURL: systemURL, backend: receiptWarnBackend)
    if case .success(let report) = receiptWarnResult {
        try expect(report.warnings.count == 1, "receipt failure must emit a partial-success warning")
        try expect(
            report.outputLines.contains(where: { $0.hasPrefix(TyperetUninstallerCore.warningLinePrefix) }),
            "receipt warning must appear in CLI output lines"
        )
    } else {
        throw TestFailure(message: "receipt forget failure after bundle removal should return partial-success report with warning")
    }

    let leftoverBackend = FakeSystemUninstallBackend(leaveBehindAfterRemove: true)
    if case .failure(.removalFailed) = TyperetUninstallerCore.runSystemUninstall(bundleURL: systemURL, backend: leftoverBackend) {
        // expected
    } else {
        throw TestFailure(message: "leftover bundle after remove must fail")
    }
}

try run("auto update configuration defaults to enabled and round-trips through config.json") {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-auto-update-cfg-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let configURL = tempDir.appendingPathComponent("config.json")
    try expect(TyperetFTConfiguration().autoUpdateCheckEnabled == true, "autoUpdateCheckEnabled must default to true")

    let legacyJSON = #"{"schema_version":1,"context":{"enabled":true}}"#
    try Data(legacyJSON.utf8).write(to: configURL)
    let loadedLegacy = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(loadedLegacy.autoUpdateCheckEnabled == true, "missing auto_update key must default to true")

    let disabled = TyperetFTConfiguration(autoUpdateCheckEnabled: false)
    try disabled.save(configURL: configURL)
    let reloaded = try TyperetFTConfiguration.load(configURL: configURL)
    try expect(reloaded.autoUpdateCheckEnabled == false, "autoUpdateCheckEnabled=false must persist")
}

try run("updater numeric and app version comparison handles semantic versions and same-version rebuilds") {
    try expect(TyperetNumericVersion("0.1") == TyperetNumericVersion("0.1.0"), "trailing zero must compare equal")
    try expect(TyperetNumericVersion("0.1.0")! < TyperetNumericVersion("0.1.1")!, "patch bump must be newer")
    try expect(TyperetNumericVersion("0.2.0")! < TyperetNumericVersion("0.10.0")!, "numeric comparison must not be lexicographic")
    try expect(TyperetNumericVersion("14.0")! <= TyperetNumericVersion("14.5.1")!, "OS version comparison")
    try expect(TyperetNumericVersion("") == nil, "empty version must fail")
    try expect(TyperetNumericVersion("1..0") == nil, "empty segment must fail")
    try expect(TyperetNumericVersion("0.1.0-beta") == nil, "non-numeric segment must fail")

    let v010a = TyperetAppVersion(shortVersion: "0.1.0", build: "20261231010000")!
    let v010b = TyperetAppVersion(shortVersion: "0.1.0", build: "20261231020000")!
    let v020a = TyperetAppVersion(shortVersion: "0.2.0", build: "20261230010000")!
    try expect(v010a < v010b, "same shortVersion must compare build")
    try expect(v010b < v020a, "higher shortVersion must win even with lower build")
    try expect(v010a.displayVersion == "v0.1.0", "displayVersion formatting")
}

try run("updater download and manifest URL policy enforces HTTPS and strict allowlist") {
    try expect(
        TyperetUpdateDownloadPolicy.isAllowedManifestURL(TyperetUpdaterCore.defaultManifestURL),
        "default manifest URL must be allowed"
    )
    try expect(
        !TyperetUpdateDownloadPolicy.isAllowedManifestURL(URL(string: "http://typeret.app/updates/macos/latest.json")!),
        "HTTP manifest URL must be rejected"
    )
    try expect(
        !TyperetUpdateDownloadPolicy.isAllowedManifestURL(URL(string: "https://evil.example/updates/macos/latest.json")!),
        "foreign manifest host must be rejected"
    )

    for allowed in [
        "https://typeret.app/downloads/TyperetInputMethod-0.2.0.pkg",
        "https://github.com/typeret/typeret/releases/download/v0.2.0/TyperetInputMethod-0.2.0.pkg",
        "https://objects.githubusercontent.com/github-production-release-asset-123/foo.pkg",
        "https://release-assets.githubusercontent.com/github-production-release-asset-123/foo.pkg"
    ] {
        try expect(
            TyperetUpdateDownloadPolicy.isAllowedDownloadURL(URL(string: allowed)!),
            "expected allowed download URL: \(allowed)"
        )
    }

    for blocked in [
        "http://github.com/typeret/typeret/releases/download/v0.2.0/TyperetInputMethod-0.2.0.pkg",
        "https://github.com/attacker/typeret/releases/download/v0.2.0/TyperetInputMethod-0.2.0.pkg",
        "https://typeret.app:8443/downloads/TyperetInputMethod-0.2.0.pkg",
        "https://user:pass@typeret.app/downloads/TyperetInputMethod-0.2.0.pkg",
        "https://evil.example/TyperetInputMethod-0.2.0.pkg",
        "file:///tmp/TyperetInputMethod-0.2.0.pkg"
    ] {
        try expect(
            !TyperetUpdateDownloadPolicy.isAllowedDownloadURL(URL(string: blocked)!),
            "expected blocked download URL: \(blocked)"
        )
    }

    try expect(
        TyperetUpdateDownloadPolicy.isAllowedReleaseNotesURL(URL(string: "https://github.com/typeret/typeret/releases/tag/v0.2.0")!),
        "typeret GitHub release tag URL must be allowed"
    )
    try expect(
        !TyperetUpdateDownloadPolicy.isAllowedReleaseNotesURL(URL(string: "https://evil.example/phish")!),
        "foreign release notes URL must be rejected"
    )
}

try run("updater manifest parsing, decision evaluation, and private state persistence work end-to-end") {
    let sha = String(repeating: "a", count: 64)
    let rawJSON = """
    {
      "schema_version": 1,
      "version": "0.2.0",
      "build": "20270105120000",
      "min_macos": "14.0",
      "published_at": "2027-01-05T12:00:00Z",
      "url": "https://github.com/typeret/typeret/releases/download/v0.2.0/TyperetInputMethod-0.2.0.pkg",
      "sha256": "\(sha.uppercased())",
      "size": 17184628,
      "release_notes": "- 変換速度を改善\\n- 自動アップデート対応",
      "release_notes_url": "https://github.com/typeret/typeret/releases/tag/v0.2.0"
    }
    """
    let manifest = try TyperetUpdateManifest.parse(data: Data(rawJSON.utf8))
    try expect(manifest.version == "0.2.0", "parsed version")
    try expect(manifest.build == "20270105120000", "parsed build")
    try expect(manifest.sha256 == sha, "sha256 must normalize to lowercase")
    try expect(manifest.safePackageFilename == "TyperetInputMethod-0.2.0.pkg", "safe filename")
    try expect(manifest.singleLineReleaseNotesSummary == "変換速度を改善", "first bullet line summary")

    let current = TyperetAppVersion(shortVersion: "0.1.0", build: "20261231015928")!
    let macOS14 = TyperetNumericVersion("14.5.0")!
    let macOS13 = TyperetNumericVersion("13.6.0")!
    var state = TyperetUpdateState()

    try expect(
        TyperetUpdaterCore.evaluate(
            manifest: manifest,
            currentVersion: current,
            currentOSVersion: macOS14,
            state: state,
            manual: false
        ) == .updateAvailable(manifest: manifest, shouldPresentBanner: true),
        "first auto check should present banner"
    )
    try expect(
        TyperetUpdaterCore.evaluate(
            manifest: manifest,
            currentVersion: current,
            currentOSVersion: macOS13,
            state: state,
            manual: true
        ) == .unsupportedOS(manifest: manifest),
        "older macOS must return .unsupportedOS"
    )

    state.markBannerNotified(for: manifest)
    try expect(
        TyperetUpdaterCore.evaluate(
            manifest: manifest,
            currentVersion: current,
            currentOSVersion: macOS14,
            state: state,
            manual: false
        ) == .updateAvailable(manifest: manifest, shouldPresentBanner: false),
        "already-notified version must not re-present banner"
    )

    state.markSkipped(manifest)
    try expect(
        TyperetUpdaterCore.evaluate(
            manifest: manifest,
            currentVersion: current,
            currentOSVersion: macOS14,
            state: state,
            manual: false
        ) == .skipped(manifest: manifest),
        "skipped version must be suppressed in auto check"
    )
    try expect(
        TyperetUpdaterCore.evaluate(
            manifest: manifest,
            currentVersion: current,
            currentOSVersion: macOS14,
            state: state,
            manual: true
        ) == .updateAvailable(manifest: manifest, shouldPresentBanner: false),
        "manual check must still surface skipped version without banner"
    )

    let sameOrNewer = TyperetAppVersion(shortVersion: "0.2.0", build: "20270105120000")!
    try expect(
        TyperetUpdaterCore.evaluate(
            manifest: manifest,
            currentVersion: sameOrNewer,
            currentOSVersion: macOS14,
            state: state,
            manual: true
        ) == .upToDate,
        "matching version+build must be upToDate"
    )

    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeret-update-state-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let stateURL = tempDir.appendingPathComponent("update-state.json")

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    state.lastCheckedAt = now
    try state.save(stateURL: stateURL)
    let loadedState = TyperetUpdateState.load(stateURL: stateURL)
    try expect(loadedState.skippedVersion == "0.2.0", "skippedVersion persisted")
    try expect(loadedState.notifiedBannerBuild == "20270105120000", "notifiedBannerBuild persisted")
    try expect(!loadedState.shouldAutoCheck(now: now.addingTimeInterval(3600)), "should not re-check within 24h")
    try expect(loadedState.shouldAutoCheck(now: now.addingTimeInterval(24 * 60 * 60 + 1)), "should re-check after 24h")
}

try run("updater signature, notarization, and Distribution anti-replay verifiers enforce strict checks") {
    let validPkgutilOutput = """
    Package "TyperetInputMethod-0.2.0.pkg":
       Status: signed by a developer certificate issued by Apple for distribution
       Notarization: trusted by the Apple notary service
       Signed with a trusted timestamp on: 2027-01-05 12:00:00 +0000
       Certificate Chain:
        1. Developer ID Installer: Kazunori Kajihiro (KC79NZSUM4)
           Expires: 2031-01-01 00:00:00 +0000
        2. Developer ID Certification Authority
           Expires: 2031-09-17 00:00:00 +0000
        3. Apple Root CA
           Expires: 2035-02-09 21:40:36 +0000
    """
    if case .success = TyperetUpdaterCore.verifyPkgutilSignatureOutput(validPkgutilOutput, exitCode: 0) {
        // expected
    } else {
        throw TestFailure(message: "valid Developer ID Installer signature must pass")
    }

    let wrongTeamOutput = validPkgutilOutput.replacingOccurrences(of: "(KC79NZSUM4)", with: "(EVILTEAM99)")
    if case .failure(.invalidSignature) = TyperetUpdaterCore.verifyPkgutilSignatureOutput(wrongTeamOutput, exitCode: 0) {
        // expected
    } else {
        throw TestFailure(message: "wrong Team ID must be rejected")
    }

    let validSpctl = "TyperetInputMethod-0.2.0.pkg: accepted\nsource=Notarized Developer ID\norigin=Developer ID Installer: Kazunori Kajihiro (KC79NZSUM4)\n"
    if case .success = TyperetUpdaterCore.verifySpctlAssessmentOutput(validSpctl, exitCode: 0) {
        // expected
    } else {
        throw TestFailure(message: "Notarized Developer ID spctl output must pass")
    }
    if case .failure(.notarizationRequired) = TyperetUpdaterCore.verifySpctlAssessmentOutput("pkg: accepted\nsource=Developer ID\n", exitCode: 0) {
        // expected
    } else {
        throw TestFailure(message: "non-notarized spctl output must be rejected")
    }
    let unnotarizedOverrideSpctl = "TyperetInputMethod-0.2.0.pkg: accepted\nsource=Unnotarized Developer ID\noverride=security disabled\n"
    if case .failure(.notarizationRequired) = TyperetUpdaterCore.verifySpctlAssessmentOutput(unnotarizedOverrideSpctl, exitCode: 0) {
        // expected
    } else {
        throw TestFailure(message: "Unnotarized Developer ID / security disabled spctl output must be rejected")
    }
    let notarizedWithOverrideSpctl = "TyperetInputMethod-0.2.0.pkg: accepted\nsource=Notarized Developer ID\noverride=security disabled\n"
    if case .failure(.notarizationRequired) = TyperetUpdaterCore.verifySpctlAssessmentOutput(notarizedWithOverrideSpctl, exitCode: 0) {
        // expected
    } else {
        throw TestFailure(message: "spctl output with override=security disabled must be rejected")
    }

    let validDistribution = """
    <?xml version="1.0" encoding="utf-8"?>
    <installer-gui-script minSpecVersion="2">
      <pkg-ref id="app.typeret.inputmethod.typeret" version="0.2.0">#TyperetInputMethod-component.pkg</pkg-ref>
      <pkg-ref id="app.typeret.inputmethod.typeret">
        <bundle-version>
          <bundle CFBundleShortVersionString="0.2.0" CFBundleVersion="20270105120000" id="app.typeret.inputmethod.typeret" path="Library/Input Methods/TyperetInputMethod.app"/>
        </bundle-version>
      </pkg-ref>
    </installer-gui-script>
    """
    if case .success = TyperetUpdaterCore.verifyDistributionXML(
        Data(validDistribution.utf8),
        expectedVersion: "0.2.0",
        expectedBuild: "20270105120000"
    ) {
        // expected
    } else {
        throw TestFailure(message: "matching Distribution XML version and build must pass")
    }
    if case .failure(.packageMetadataMismatch) = TyperetUpdaterCore.verifyDistributionXML(
        Data(validDistribution.utf8),
        expectedVersion: "0.2.0",
        expectedBuild: "20270106000000"
    ) {
        // expected anti-replay rejection
    } else {
        throw TestFailure(message: "mismatched Distribution build must fail anti-replay check")
    }
}

try run("conversion error notice classifies network, timeout, HTTP, and config failures") {
    let offline = TyperetConversionErrorNotice.from(URLError(.notConnectedToInternet))
    try expect(offline.kind == .offline, "notConnectedToInternet must map to offline")
    try expect(offline.title == "変換サーバーに接続できません", "offline title mismatch")
    try expect(offline.hint.contains("Tab"), "offline hint should guide user to local Tab conversion")

    let timeout = TyperetConversionErrorNotice.from(URLError(.timedOut))
    try expect(timeout.kind == .timeout, "timedOut must map to timeout")

    let gatewayTimeout = TyperetConversionErrorNotice.from(TyperetFTError.httpStatus(504, "timeout"))
    try expect(gatewayTimeout.kind == .timeout && gatewayTimeout.statusCode == 504, "504 must map to timeout")

    let rateLimitedWithRetry = TyperetConversionErrorNotice.from(
        TyperetFTError.httpStatus(429, "too many", retryAfterSeconds: 10)
    )
    try expect(rateLimitedWithRetry.kind == .rateLimited, "429 must map to rateLimited")
    try expect(rateLimitedWithRetry.title.contains("10秒"), "Retry-After seconds should be surfaced")

    let rateLimitedNoRetry = TyperetConversionErrorNotice.from(TyperetFTError.httpStatus(429, "too many"))
    try expect(rateLimitedNoRetry.kind == .rateLimited, "429 without Retry-After must map to rateLimited")
    try expect(!rateLimitedNoRetry.title.contains("秒"), "429 without Retry-After must not invent seconds")

    let unavailable = TyperetConversionErrorNotice.from(TyperetFTError.httpStatus(503, "overloaded"))
    try expect(unavailable.kind == .serverUnavailable && unavailable.statusCode == 503, "503 must map to serverUnavailable")

    let tooLarge = TyperetConversionErrorNotice.from(TyperetFTError.httpStatus(413, "payload too large"))
    try expect(tooLarge.kind == .inputTooLarge, "413 must map to inputTooLarge")

    let badRequest = TyperetConversionErrorNotice.from(TyperetFTError.httpStatus(400, "bad"))
    try expect(badRequest.kind == .badRequest, "400 must map to badRequest")

    let invalidResp = TyperetConversionErrorNotice.from(TyperetFTError.invalidResponse("empty"))
    try expect(invalidResp.kind == .invalidResponse, "invalidResponse must map to invalidResponse")

    let configErr = TyperetConversionErrorNotice.from(TyperetFTError.invalidConfig("bad json"))
    try expect(configErr == TyperetConversionErrorNotice.configurationUnavailable(), "invalidConfig must map to configurationUnavailable")

    let serverErr = TyperetConversionErrorNotice.from(TyperetFTError.httpStatus(500, "boom"))
    try expect(serverErr.kind == .other && serverErr.title.contains("HTTP 500"), "500 should surface status code")

    let retryNow = Date(timeIntervalSince1970: 1_700_000_000)
    try expect(TyperetFTClient.parseRetryAfterSeconds(from: "15", now: retryNow) == 15, "numeric Retry-After failed")
    try expect(
        TyperetFTClient.parseRetryAfterSeconds(from: "Tue, 14 Nov 2023 22:13:45 GMT", now: retryNow) == 25,
        "HTTP-date Retry-After failed"
    )
    try expect(TyperetFTClient.parseRetryAfterSeconds(from: "invalid", now: retryNow) == nil, "invalid Retry-After must be nil")
}

try run("conversion error HUD placement positions below caret, flips above near bottom, and falls back to top-right") {
    let mainScreen = TyperetHUDScreenBounds(
        frame: TyperetHUDRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: TyperetHUDRect(x: 0, y: 60, width: 1440, height: 815)
    )
    let panelSize = TyperetHUDSize(width: 280, height: 54)

    // Normal caret in middle of screen -> below caret.
    let midPlacement = TyperetHUDPlacement.resolve(
        panelSize: panelSize,
        caretRect: TyperetHUDRect(x: 400, y: 500, width: 10, height: 18),
        screens: [mainScreen],
        fallbackScreen: mainScreen
    )
    try expect(midPlacement.anchorMode == .belowCaret, "middle caret should place HUD below")
    try expect(midPlacement.frame.x == 400, "HUD X should align with caret minX")
    try expect(midPlacement.frame.y == 500 - TyperetHUDPlacement.caretGap - 54, "HUD Y should be below caret")

    // Caret near bottom visible edge -> flips above caret.
    let bottomPlacement = TyperetHUDPlacement.resolve(
        panelSize: panelSize,
        caretRect: TyperetHUDRect(x: 400, y: 80, width: 10, height: 18),
        screens: [mainScreen],
        fallbackScreen: mainScreen
    )
    try expect(bottomPlacement.anchorMode == .aboveCaret, "bottom caret should flip HUD above")
    try expect(bottomPlacement.frame.y == 80 + 18 + TyperetHUDPlacement.caretGap, "flipped HUD Y should sit above caret")

    // Caret near right edge -> clamps X inside visible frame.
    let rightPlacement = TyperetHUDPlacement.resolve(
        panelSize: panelSize,
        caretRect: TyperetHUDRect(x: 1380, y: 500, width: 10, height: 18),
        screens: [mainScreen],
        fallbackScreen: mainScreen
    )
    try expect(rightPlacement.anchorMode == .belowCaret, "right-edge caret still sits below")
    try expect(
        rightPlacement.frame.x == mainScreen.visibleFrame.maxX - panelSize.width - TyperetHUDPlacement.screenMargin,
        "HUD X should clamp to right margin"
    )

    // Zero / placeholder caret rects -> top-right fallback.
    for bogus in [
        nil,
        TyperetHUDRect(x: 0, y: 0, width: 0, height: 0),
        TyperetHUDRect(x: 0, y: 0, width: 0, height: 16),
        TyperetHUDRect(x: -5000, y: 200, width: 10, height: 18)
    ] {
        let fallback = TyperetHUDPlacement.resolve(
            panelSize: panelSize,
            caretRect: bogus,
            screens: [mainScreen],
            fallbackScreen: mainScreen,
            fallbackTopOffset: 100
        )
        try expect(fallback.anchorMode == .topRightFallback, "invalid caret must fall back to top-right")
        try expect(
            fallback.frame.x == mainScreen.visibleFrame.maxX - panelSize.width - TyperetHUDPlacement.fallbackRightMargin,
            "fallback X mismatch"
        )
        try expect(
            fallback.frame.y == mainScreen.visibleFrame.maxY - panelSize.height - TyperetHUDPlacement.fallbackTopMargin - 100,
            "fallback Y should respect top offset"
        )
    }
}

print("TyperetInputMethodCoreTests passed")
