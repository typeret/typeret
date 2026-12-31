#!/usr/bin/env python3
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Sources/TyperetInputMethod/TyperetInputController.swift"
CORE = ROOT / "Sources/TyperetInputMethodCore/InputSession.swift"


def fail(message: str) -> None:
    print(message, file=sys.stderr)
    raise SystemExit(1)


text = SOURCE.read_text(encoding="utf-8")
core_text = CORE.read_text(encoding="utf-8")

required_snippets = {
    "objc controller name": "@objc(TyperetInputController)",
    "mode setting": "override func setValue(_ value: Any!, forTag tag: Int, client sender: Any!)",
    "mode setting restores composition": "restoreCompositionAfterInputModeChange(client: sender)",
    "mode restore helper": "private func restoreCompositionAfterInputModeChange(client: Any!)",
    "mode restore reissues marked text": "updateMarkedText(client: client)",
    "event handling": "override func handle(_ event: NSEvent!, client sender: Any!) -> Bool",
    "inputText key route": "override func inputText(_ string: String!, key keyCode: Int, modifiers flags: Int, client sender: Any!) -> Bool",
    "inputText text route": "override func inputText(_ string: String!, client sender: Any!) -> Bool",
    "inputText key returns handled result": "return handleInput(\n            characters: string ?? \"\",\n            keyCode: UInt16(keyCode)",
    "inputText text returns handled result": "return handleInput(\n            characters: string ?? \"\",\n            keyCode: 0",
    "command route": "override func didCommand(by selector: Selector!, client sender: Any!) -> Bool",
    "command enter route": "#selector(NSResponder.insertNewline(_:))",
    "command field editor enter route": "#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))",
    "command enter handler": "return handleEnter(client: sender)",
    "command backspace route": "#selector(NSResponder.deleteBackward(_:))",
    "command deleteForward route": "#selector(NSResponder.deleteForward(_:))",
    "command deleteToEndOfLine route": "#selector(NSResponder.deleteToEndOfLine(_:))",
    "command deleteToEndOfParagraph route": "#selector(NSResponder.deleteToEndOfParagraph(_:))",
    "command deleteToBeginningOfLine route": "#selector(NSResponder.deleteToBeginningOfLine(_:))",
    "command deleteToBeginningOfParagraph route": "#selector(NSResponder.deleteToBeginningOfParagraph(_:))",
    "command moveBackward route": "#selector(NSResponder.moveBackward(_:))",
    "command moveForward route": "#selector(NSResponder.moveForward(_:))",
    "command moveToBeginningOfParagraph route": "#selector(NSResponder.moveToBeginningOfParagraph(_:))",
    "command moveToEndOfParagraph route": "#selector(NSResponder.moveToEndOfParagraph(_:))",
    "command escape route": "#selector(NSResponder.cancelOperation(_:))",
    "escape handler": "private func handleEscape(client: Any!) -> Bool",
    "shared input handler": "private func handleInput(",
    "enter character route": "isEnter(characters: characters, keyCode: keyCode)",
    "enter character detector": "characters == \"\\r\" || characters == \"\\n\"",
    "jis kana key route": "isJISKanaKey(characters: characters, keyCode: keyCode, modifiers: modifiers)",
    "jis kana key detector": "private func isJISKanaKey(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool",
    "jis kana key control character": "characters == \"\\u{10}\"",
    "shift space route": "isShiftSpace(characters: characters, keyCode: keyCode, modifiers: modifiers)",
    "shift space detector": "private func isShiftSpace(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool",
    "shift space fullwidth commit": 'commit("\\u{3000}", client: sender)',
    "recognized key events": "override func recognizedEvents(_ sender: Any!) -> Int",
    "control-h backspace": "let isControlBackspace = modifiers.contains(.control)",
    "delete forward route": "if isDeleteForward(characters: characters, keyCode: keyCode, modifiers: modifiers) {",
    "delete to end route": "if isDeleteToEndOfLine(characters: characters, keyCode: keyCode, modifiers: modifiers) {",
    "delete to beginning route": "if isDeleteToBeginningOfLine(characters: characters, keyCode: keyCode, modifiers: modifiers) {",
    "control cancel route": "if isControlCancel(characters: characters, keyCode: keyCode, modifiers: modifiers) {",
    "delete forward handler": "private func handleDeleteForward(client: Any!) -> Bool",
    "delete to end handler": "private func handleDeleteToEndOfLine(client: Any!) -> Bool",
    "delete to beginning handler": "private func handleDeleteToBeginningOfLine(client: Any!) -> Bool",
    "control cancel handler": "private func handleControlCancel(client: Any!) -> Bool",
    "delete forward detector": "private func isDeleteForward(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool",
    "delete to end detector": "private func isDeleteToEndOfLine(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool",
    "delete to beginning detector": "private func isDeleteToBeginningOfLine(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool",
    "control cancel detector": "private func isControlCancel(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool",
    "left movement": "private func isMoveLeft(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool",
    "right movement": "private func isMoveRight(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool",
    "start movement": "private func isMoveToStart(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool",
    "end movement": "private func isMoveToEnd(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool",
    "cursor selection": "session.displayCursorUTF16Offset()",
    "direct command forward route": "shouldForwardDirectCommandInput(characters: characters, client: sender)",
    "direct command forward helper": "private func shouldForwardDirectCommandInput(characters: String, client: Any!) -> Bool",
    "direct command prefix helper": "private func isDirectCommandPrefix(_ characters: String) -> Bool",
    "agent command prefixes": 'return first == "/" || first == "$" || first == "@"',
    "direct command context helper": "private func isDirectCommandLineContext(_ inputClient: IMKTextInput) -> Bool",
    "direct command transient state": "private var directCommandForwardingState: TyperetDirectCommandForwardingState?",
    "direct command boundary guard": "isDirectCommandTokenBoundary(inputClient, selectedRange: selectedRange)",
    "direct command cursor validation": "state.accepts(",
    "direct command whitespace reset": "TyperetInputSession.shouldEndDirectCommandForwarding(after: characters)",
    "direct command boundary exact range": "guard actualRange == range, direct.utf16.count == 1",
    "direct command attributed boundary length": "guard attributed.utf16.count == 1",
    "direct command end logging": 'event: "input.direct_command_ended"',
    "direct command selected range": "let selectedRange = inputClient.selectedRange()",
    "direct command core token context": "TyperetInputSession.isDirectCommandTokenContext(beforeCursor: beforeCursor)",
    "markdown direct prefix hook": "commitMarkdownDirectPrefixIfNeeded(client: sender)",
    "markdown direct prefix helper": "private func commitMarkdownDirectPrefixIfNeeded(client: Any!) -> Bool",
    "markdown lightweight before context": "editingContextReader.readMarkdownBeforeContext(",
    "markdown direct commit event": 'event: "markdown.direct_committed"',
    "conversion started event": 'event: "conversion.started"',
    "conversion completed event": 'event: "conversion.completed"',
    "conversion committed event": 'event: "conversion.committed"',
    "slow conversion on enter": "startSlowConversion(client: client)",
    "typeret FT client conversion": "slowClient.convert(",
    "prewarm context cache reuse": "prewarmContextCompositionID == compositionID",
    "prewarm context cache result": 'result: "prewarm_cache"',
    "client identity matcher": "TyperetClientIdentityMatcher.matches(",
    "active client requires expected source": "let expectedSource",
    "direct command unique client identifier": "TyperetClientIdentityMatcher.directCommandIdentifier(source.clientIdentity)",
    "settings menu": '#selector(openSettings(_:))',
    "tab key route": 'let isTabKey = keyCode == 48 || characters == "\\t"',
    "backtab character route": 'let isBacktabCharacter = characters == "\\u{19}"',
    "shift tab route": "if isBacktabCharacter || modifiers.contains(.shift) {\n                return handlePreviousCandidate(client: sender)",
    "arrow modifier guard": "let candidateNavigationModifiers = modifiers.intersection([.command, .control, .option, .shift])",
    "candidate arrow guard": "if session.isSelectingCandidate, candidateNavigationModifiers.isEmpty {",
    "down arrow route": "if keyCode == 125 {\n                return handleNextCandidate(client: sender)",
    "up arrow route": "if keyCode == 126 {\n                return handlePreviousCandidate(client: sender)",
    "command tab route": "case #selector(NSResponder.insertTab(_:)):\n            return handleTab(client: sender)",
    "command backtab route": "case #selector(NSResponder.insertBacktab(_:)):\n            return handlePreviousCandidate(client: sender)",
    "command moveUp candidate route": "case #selector(NSResponder.moveUp(_:)):\n            return session.isSelectingCandidate ? handlePreviousCandidate(client: sender) : false",
    "command moveDown candidate route": "case #selector(NSResponder.moveDown(_:)):\n            return session.isSelectingCandidate ? handleNextCandidate(client: sender) : false",
    "tab handler": "private func handleTab(client: Any!) -> Bool",
    "direct conversion route": "if let directMode = directConversionMode(",
    "direct conversion detector": "private func directConversionMode(",
    "direct conversion f6 keycode": "case UInt16(kVK_F6):",
    "direct conversion f7 keycode": "case UInt16(kVK_F7):",
    "direct conversion f8 keycode": "case UInt16(kVK_F8):",
    "direct conversion f9 keycode": "case UInt16(kVK_F9):",
    "direct conversion handler": "private func handleDirectConversion(",
    "direct conversion enter commit": 'return commitDirectConversion(client: client, reason: "direct_conversion_enter")',
    "direct conversion normal char commit": 'commitDirectConversion(client: sender, reason: "direct_conversion_then_input")',
    "direct conversion escape cancel": "session.cancelDirectConversion()",
    "direct conversion commit helper": "private func commitDirectConversion(client: Any!, reason: String) -> Bool",
    "empty raw tab guard": "guard !session.snapshot.rawBuffer.isEmpty else {\n            return false\n        }\n        cancelActivePrewarm(resetState: false)",
    "tab candidate transition": "let outcome = session.handleTab {",
    "next candidate handler": "private func handleNextCandidate(client: Any!) -> Bool",
    "previous candidate handler": "private func handlePreviousCandidate(client: Any!) -> Bool",
    "candidate generator call": "TyperetCandidateGenerator.generate(",
    "static dictionary lazy store": "TyperetStaticDictionaryStore.shared.current()",
    "candidate enter commit": 'return commitSelectedCandidate(client: client, reason: "candidate_enter")',
    "candidate escape cancel": "session.cancelCandidateSelection()",
    "candidate backspace hide panel": "let wasSelectingCandidate = session.isSelectingCandidate",
    "candidate normal char commit": 'commitSelectedCandidate(client: sender, reason: "candidate_then_input")',
    "candidate commit helper": "private func commitSelectedCandidate(client: Any!, reason: String) -> Bool",
    "candidate panel type": "panelType: kIMKSingleColumnScrollingCandidatePanel",
    "candidate panel update": "panel.update()",
    "candidate panel show": "panel.show(kIMKLocateCandidatesBelowHint)",
    "candidate panel move down": "panel.moveDown(self)",
    "candidate panel move up": "panel.moveUp(self)",
    "candidate panel hide": "private func hideCandidatePanel()",
    "candidate panel server key events": "IMKCandidatesSendServerKeyEventFirst",
    "candidate panel registry": "private final class TyperetCandidatePanelRegistry",
    "candidate panel registry shared": "static let shared = TyperetCandidatePanelRegistry()",
    "candidate panel weak owner": "weak var owner: TyperetInputController?",
    "candidate panel per-server key": "entries[ObjectIdentifier(server)]",
    "candidate panel owner check": "entry.owner === owner",
    "candidate panel owned show": "TyperetCandidatePanelRegistry.shared.panel(for: activeServer, owner: self)",
    "candidate panel owned sync": "TyperetCandidatePanelRegistry.shared.ownedPanel(for: activeServer, owner: self)",
    "candidate panel owned hide": "TyperetCandidatePanelRegistry.shared.hideIfOwned(for: server(), owner: self)",
    "candidate panel close release": "TyperetCandidatePanelRegistry.shared.releaseOwnership(for: activeServer, owner: self)",
    "candidates callback": "override func candidates(_ sender: Any!) -> [Any]!",
    "candidates callback data": "return session.candidateList",
    "candidate selection changed callback": "override func candidateSelectionChanged(_ candidateString: NSAttributedString!)",
    "candidate selection changed sync": "session.selectCandidate(matching: text)",
    "candidate selected callback": "override func candidateSelected(_ candidateString: NSAttributedString!)",
    "candidate panel click commit": "func commitCandidateFromPanelClick(selectedText: String?)",
    "candidate panel single click monitor": "func installClickMonitorIfNeeded()",
    "candidate selected commit": 'commitSelectedCandidate(client: client(), reason: "candidate_mouse_selected")',
    "prewarm suppressed during candidate selection": "guard !session.isSelectingCandidate,\n              let slowClient,",
    "deactivate hides candidate panel": "hideCandidatePanel()",
    "setValue cancels candidate selection": "session.cancelCandidateSelection()",
    "bracket replace hotkey route": "isBracketReplaceHotkey(",
    "bracket picker start helper": "private func startBracketPicker(client sender: Any!) -> Bool",
    "bracket picker key handler": "private func handleBracketPickerKeyInput(",
    "bracket picker command handler": "private func handleBracketPickerCommand(selector: Selector, client sender: Any!) -> Bool",
    "bracket picker marked text helper": "private func setBracketMarkedText(",
    "bracket picker cancel helper": "private func cancelBracketPicker(client sender: Any!)",
    "bracket picker dismiss helper": "private func dismissBracketPicker()",
}

missing = [name for name, snippet in required_snippets.items() if snippet not in text]
if missing:
    fail(f"Missing IMK controller pieces: {', '.join(missing)}")

required_core_snippets = {
    "direct command token helper": "public static func isDirectCommandTokenContext(beforeCursor: String) -> Bool",
    "direct command current line": "beforeCursor.components(separatedBy: .newlines).last",
    "direct command token boundary": "linePrefix.lastIndex(where: { $0.isWhitespace })",
    "direct command token prefixes": 'first == "/" || first == "$" || first == "@"',
    "direct command whitespace boundary": "!token.dropFirst().contains { $0.isWhitespace || $0.isNewline }",
    "markdown direct prefix helper": "public static func markdownDirectPrefixCommitText(",
}

missing_core = [
    name for name, snippet in required_core_snippets.items()
    if snippet not in core_text
]
if missing_core:
    fail(f"Missing direct command/markdown core pieces: {', '.join(missing_core)}")

for forbidden in (
    "override func commitComposition(",
    "override func cancelComposition()",
    "displayTextWithCursorMarker(",
    "updateComposition()",
    "directCommandInputMode",
    "isDirectCommandTerminator(",
):
    if forbidden in text:
        fail(f"Do not add {forbidden}; Chrome regressed when these hooks replaced the handle(_:) path")

for forbidden in (
    "scheduleSlowConversion(",
    "DispatchWorkItem",
    "asyncAfter(deadline:",
):
    if forbidden in text:
        fail(f"Do not add {forbidden}; slow conversion must be triggered only by Enter")

# Standard macOS IMKCandidates is used only for the local single-word Tab
# candidate list.  Older custom popup/reconversion/LLM-branching features must
# stay removed so they cannot interfere with the handle(_:) composition path.
for forbidden in (
    "TyperetShortCandidate",
    "TyperetCompositionPopup",
    "TyperetLoadingIndicator",
    "TyperetReconversion",
    "ConversionQuality",
    "OpenRouter",
    "TyperetCompositionDisplay",
):
    if forbidden in text:
        fail(f"Removed feature must not remain in controller: {forbidden}")

if "uniqueClientIdentifierString" in text or "uniqueClientIdentifier" in text:
    fail("Do not use unstable IMKTextInput.uniqueClientIdentifierString() for client identity")

client_unavailable_guard = "guard let currentClient = self.activeInputClient(matching: contextRead.source) else {"
guard_index = text.find(client_unavailable_guard)
if guard_index < 0:
    fail("slow conversion must revalidate the active client before committing")
guard_window = text[guard_index:guard_index + 500]
if "session.cancelSlowRequest(id: request.id, rawInput: request.rawInput)" not in guard_window:
    fail("rejected client_unavailable responses must cancel the active slow request so Enter can retry")

if "inputMode = .japanese" in text:
    fail("typeret must not keep a separate Japanese/Roman behavior switch")
if "inputMode = .roman" in text or "guard inputMode == .japanese" in text:
    fail("Compatibility Roman mode must still use Japanese conversion behavior")

handle_input_index = text.find("private func handleInput(")
handle_input_end = text.find("private func handleBackspace", handle_input_index)
if handle_input_index < 0 or handle_input_end < 0:
    fail("handleInput must stay before handleBackspace")
handle_input_block = text[handle_input_index:handle_input_end]
kana_index = handle_input_block.find("isJISKanaKey(characters: characters, keyCode: keyCode, modifiers: modifiers)")
insertable_index = handle_input_block.find("guard isInsertableASCII(characters) else")
if kana_index < 0 or insertable_index < 0 or kana_index > insertable_index:
    fail("JIS kana key must be consumed before non-ASCII pass-through")

set_value_index = text.find("override func setValue(_ value: Any!, forTag tag: Int, client sender: Any!)")
set_value_end = text.find("override func handle(_ event: NSEvent!, client sender: Any!) -> Bool", set_value_index)
if set_value_index < 0 or set_value_end < 0:
    fail("setValue must stay next to the event handling override")
set_value_block = text[set_value_index:set_value_end]
super_index = set_value_block.find("super.setValue(value, forTag: tag, client: sender)")
restore_index = set_value_block.find("restoreCompositionAfterInputModeChange(client: sender)")
if super_index < 0 or restore_index < 0 or super_index > restore_index:
    fail("setValue must restore marked text after IMK processes the input mode change")

if "session.displayText()" not in text:
    fail("marked text must use the session display text")
if "inputClient.setMarkedText(" not in text and "setCompositionMarkedText(" not in text:
    fail("marked text must be applied through IMK setMarkedText")

deactivate_index = text.find("override func deactivateServer(_ sender: Any!)")
deactivate_end = text.find("override func setValue", deactivate_index)
if deactivate_index < 0 or deactivate_end < 0:
    fail("deactivateServer must stay before setValue")
deactivate_block = text[deactivate_index:deactivate_end]
for snippet in (
    "isServerActive = false",
    'endDirectCommandForwarding(reason: "input_deactivated", client: sender)',
    "commitCurrentComposition(",
    'reason: "input_deactivated"',
    "contextCollector.deactivate()",
    "client: source(from: sender)",
):
    if snippet not in deactivate_block:
        fail(f"deactivateServer must preserve teardown hook: {snippet}")

tab_handler_index = text.find("private func handleTab(client: Any!) -> Bool")
enter_handler_index = text.find("private func handleEnter(client: Any!) -> Bool")
tab_handler_end = text.find("private func handleNextCandidate", tab_handler_index)
if tab_handler_index < 0 or tab_handler_end < 0:
    fail("Tab candidate handler must stay close to candidate navigation helpers")
tab_handler_block = text[tab_handler_index:tab_handler_end]
for snippet in (
    "guard !session.snapshot.rawBuffer.isEmpty else",
    "cancelActivePrewarm(resetState: false)",
    "TyperetCandidateGenerator.generate(",
    "session.handleTab {",
    "updateMarkedText(client: client)",
    "showCandidatePanel()",
):
    if snippet not in tab_handler_block:
        fail(f"Tab candidate handler must preserve behavior: {snippet}")

escape_index = text.find("private func handleEscape(client: Any!) -> Bool")
escape_end = text.find("private func handleTab", escape_index)
if escape_index < 0 or escape_end < 0:
    fail("handleEscape must stay before handleTab")
escape_block = text[escape_index:escape_end]
for snippet in (
    "if session.isSelectingCandidate {",
    "hideCandidatePanel()",
    "session.cancelCandidateSelection()",
    "updateMarkedText(client: client)",
    "clearComposition(client: client)",
):
    if snippet not in escape_block:
        fail(f"Escape must cancel candidate selection then clear raw composition: {snippet}")

backspace_index = text.find("private func handleBackspace(client: Any!) -> Bool")
backspace_end = text.find("private func handleCursorMove", backspace_index)
if backspace_index < 0 or backspace_end < 0:
    fail("handleBackspace must stay before cursor movement")
backspace_block = text[backspace_index:backspace_end]
for snippet in (
    "let wasSelectingCandidate = session.isSelectingCandidate",
    "session.backspace()",
    "if wasSelectingCandidate {",
    "hideCandidatePanel()",
):
    if snippet not in backspace_block:
        fail(f"Backspace must close candidates and delete one raw character: {snippet}")

candidate_panel_index = text.find("private final class TyperetCandidatePanelRegistry")
if candidate_panel_index < 0:
    fail("shared IMKCandidates panel registry must exist")
show_panel_index = text.find("private func showCandidatePanel()", candidate_panel_index)
if show_panel_index < 0:
    fail("candidate panel show helper must exist")
panel_block = text[candidate_panel_index:show_panel_index]
for snippet in (
    "static let shared = TyperetCandidatePanelRegistry()",
    "weak var owner: TyperetInputController?",
    "entries[ObjectIdentifier(server)]",
    "entry.owner === owner",
    "IMKCandidates(",
    "kIMKSingleColumnScrollingCandidatePanel",
    "setDismissesAutomatically(false)",
    "IMKCandidatesSendServerKeyEventFirst",
    "func ownedPanel(",
    "func hideIfOwned(",
    "func releaseOwnership(",
    "entry.panel.hide()",
):
    if snippet not in panel_block:
        fail(f"Shared per-server IMKCandidates panel wiring is missing: {snippet}")

panel_helpers_block = text[show_panel_index:text.find("private func restoreCompositionAfterInputModeChange", show_panel_index)]
for snippet in (
    "TyperetCandidatePanelRegistry.shared.panel(for: activeServer, owner: self)",
    "TyperetCandidatePanelRegistry.shared.ownedPanel(for: activeServer, owner: self)",
    "TyperetCandidatePanelRegistry.shared.hideIfOwned(for: server(), owner: self)",
    "panel.update()",
    "panel.show(kIMKLocateCandidatesBelowHint)",
    "panel.moveDown(self)",
    "panel.moveUp(self)",
):
    if snippet not in panel_helpers_block:
        fail(f"Controller must use the shared IMKCandidates panel via ownership checks: {snippet}")

for forbidden in (
    "candidateStringIdentifier(",
    "selectCandidate(withIdentifier:",
):
    if forbidden in text:
        fail(f"Do not use broken macOS IMKCandidates identifier selection API: {forbidden}")

if "private var candidatePanel: IMKCandidates?" in text:
    fail("IMKCandidates must be shared per IMKServer instead of stored per controller")

if text.count("guard didMove || wasSelectingCandidate || wasDirectConverting else {") < 2:
    fail("Cursor movement must refresh marked text when candidate selection or direct conversion is cancelled")

cursor_move_index = text.find("private func handleCursorMove(left: Bool, client: Any!) -> Bool")
cursor_boundary_index = text.find("private func handleCursorMoveToBoundary(start: Bool, client: Any!) -> Bool")
enter_index = text.find("private func handleEnter(client: Any!) -> Bool")
if cursor_move_index < 0 or cursor_boundary_index < 0 or enter_index < 0:
    fail("cursor movement helpers must exist")
for name, block in (
    ("handleCursorMove", text[cursor_move_index:cursor_boundary_index]),
    ("handleCursorMoveToBoundary", text[cursor_boundary_index:enter_index]),
):
    guard_index = block.find("guard didMove || wasSelectingCandidate || wasDirectConverting else {")
    update_index = block.find("updateMarkedText(client: client)")
    if guard_index < 0 or update_index < 0 or update_index < guard_index:
        fail(f"{name} must update marked text after cancelling candidate selection or direct conversion")

dispatch_index = text.find("private func handleInputDispatch(")
dispatch_end = text.find("private func handleBackspace", dispatch_index)
if dispatch_index < 0 or dispatch_end < 0:
    fail("handleInputDispatch must stay before handleBackspace")
dispatch_block = text[dispatch_index:dispatch_end]
arrow_guard_index = dispatch_block.find("let candidateNavigationModifiers = modifiers.intersection([.command, .control, .option, .shift])")
down_index = dispatch_block.find("if keyCode == 125 {")
up_index = dispatch_block.find("if keyCode == 126 {")
if arrow_guard_index < 0 or down_index < arrow_guard_index or up_index < arrow_guard_index:
    fail("Arrow candidate navigation must require unmodified keys")

empty_whitespace_index = dispatch_block.find("if session.snapshot.rawBuffer.isEmpty,\n               characters.allSatisfy(\\.isWhitespace)")
shift_space_index = dispatch_block.find("isShiftSpace(characters: characters, keyCode: keyCode, modifiers: modifiers)")
fullwidth_commit_index = dispatch_block.find('commit("\\u{3000}", client: sender)')
if empty_whitespace_index < 0 or shift_space_index < empty_whitespace_index or fullwidth_commit_index < shift_space_index:
    fail("Shift+Space full-width space commit must run only inside the empty-buffer whitespace branch")

for snippet in (
    "TyperetScreenContextProvider.isSensitiveApp(bundleIdentifier: clientSource.bundleIdentifier)",
    'completeLocalRawRequest(request, client: client, reason: "secure_raw_commit", redactLogs: true)',
    'event: "conversion.secure_raw_committed"',
    "editingContextReader.readAppMetadata(source: lookup.source)?.isSecure == true",
    "preserveRawText: true",
    'data["redacted"] = true',
):
    if snippet not in text:
        fail(f"Secure input fail-closed local raw commit hook is missing: {snippet}")

for snippet in (
    "TyperetConversionErrorNotice.from(error)",
    "TyperetConversionErrorHUDController.shared.show(",
    "TyperetConversionErrorHUDController.shared.dismiss(animated: false)",
    "private func caretScreenRect(for client: Any!) -> CGRect?",
):
    if snippet not in text:
        fail(f"Conversion error HUD hook is missing: {snippet}")

print("Input controller IMK hook check passed")
