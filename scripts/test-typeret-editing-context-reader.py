#!/usr/bin/env python3
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Sources/TyperetInputMethod/TyperetEditingContextReader.swift"
CONTROLLER = ROOT / "Sources/TyperetInputMethod/TyperetInputController.swift"
COLLECTOR = ROOT / "Sources/TyperetInputMethod/TyperetContextCollector.swift"
LOGGER = ROOT / "Sources/TyperetInputMethod/TyperetLogger.swift"


def fail(message: str) -> None:
    print(message, file=sys.stderr)
    raise SystemExit(1)


text = SOURCE.read_text(encoding="utf-8")
controller_text = CONTROLLER.read_text(encoding="utf-8")
collector_text = COLLECTOR.read_text(encoding="utf-8")
logger_text = LOGGER.read_text(encoding="utf-8")

required_snippets = {
    "ax trust guard": "guard Self.hasAccessibilityTrust(source: source.description) else",
    "ax no-prompt helper": "private static func hasAccessibilityTrust(source: String) -> Bool",
    "ax skipped log": "event: \"context.ax_skipped\"",
    "ax timeout": "AXUIElementSetMessagingTimeout",
    "focused ax retry": "copyFocusedAXElementAttribute",
    "focused ax retry delay": "axFocusRetryDelay",
    "ax metadata reader": "private func readAccessibilityMetadata(source: TyperetEditingContextClientSource)",
    "secure role gate": "TyperetAppContext.isSecureTextInput(role: role, subrole: subrole)",
    "focused window without focused element": "windowOnlyAppContext(",
    "app title fallback": "appElement.flatMap { copyAXTextAttribute($0, kAXTitleAttribute) }",
    "source app name title fallback": "source.appName",
    "fixed role attribute": "kAXRoleAttribute",
    "fixed subrole attribute": "kAXSubroleAttribute",
    "fixed window attribute": "kAXWindowAttribute",
    "fixed focused window attribute": "kAXFocusedWindowAttribute",
    "fixed title attribute": "kAXTitleAttribute",
    "fixed placeholder attribute": "kAXPlaceholderValueAttribute",
    "fixed description attribute": "kAXDescriptionAttribute",
    "help fallback attribute": "kAXHelpAttribute",
    "fixed document attribute": "kAXDocumentAttribute",
    "url fallback attribute": "kAXURLAttribute",
    "ranked focused metadata": "private func bestFocusedMetadata(",
    "selected text range rank signal": "kAXSelectedTextRangeAttribute",
}

missing = [name for name, snippet in required_snippets.items() if snippet not in text]
if missing:
    fail(f"Missing editing context reader guardrails: {', '.join(missing)}")

for forbidden in (
    "AXIsProcessTrustedWithOptions",
    "kAXTrustedCheckOptionPrompt",
    "context.after.isEmpty || context.selected.isEmpty",
    "_ = Self.ensureAccessibilityTrust",
    "private static func ensureAccessibilityTrust",
    "AXUIElementCopyAttributeNames",
    "kAXChildrenAttribute",
    "kAXVisibleChildrenAttribute",
    "perf editing_context_ax_",
    "perf editing_context_string",
    "func read(from client:",
    "readFromAccessibility(",
):
    if forbidden in text:
        fail(f"Do not add {forbidden}; Enter handling must not synchronously prompt or do broad AX fallback")

controller_required_snippets = {
    "context cache lookup": "contextCollector.cachedMetadata(for: inputClient)",
    "fresh cursor context": "editingContextReader.readCursorContext(",
    "enter no ax sync log": "\"no_ax_sync\": true",
    "markdown lightweight before context": "editingContextReader.readMarkdownBeforeContext(",
    "conversion started event": "event: \"conversion.started\"",
    "context preview in conversion started": "\"context\": TyperetLogger.shared.editingContextData(editingContext)",
}

missing_controller = [
    name for name, snippet in controller_required_snippets.items()
    if snippet not in controller_text
]
if missing_controller:
    fail(f"Missing controller hot-path guardrails: {', '.join(missing_controller)}")

for forbidden in (
    "readEditingContext(",
    "editingContextReader.read(",
    "controller_read_editing_context",
    "read_context_ms",
    "TyperetLogger.shared.info(\"",
    "TyperetLogger.shared.error(\"",
):
    if forbidden in controller_text:
        fail(f"Do not add {forbidden}; Enter and Markdown hot paths must not call the full editing-context reader")

collector_required_snippets = {
    "background queue": "DispatchQueue(label: \"typeret.inputmethod.context-collector\", qos: .utility)",
    "background ax metadata": "reader.readAppMetadata(source: source)",
    "cache lookup event": "event: \"context.cache_lookup\"",
    "cache refresh event": "event: \"context.cache_refreshed\"",
    "negative cache": "negativeTTL",
    "cache key uses stable process identity": "processIdentifier: source.processIdentifier",
}

missing_collector = [
    name for name, snippet in collector_required_snippets.items()
    if snippet not in collector_text
]
if missing_collector:
    fail(f"Missing context collector guardrails: {', '.join(missing_collector)}")

if "uniqueClientIdentifier" in collector_text:
    fail("Editing context cache key must not use unstable uniqueClientIdentifierString()")
if "uniqueClientIdentifierString" in text or "uniqueClientIdentifierString" in controller_text:
    fail("Editing context code must not use unstable uniqueClientIdentifierString()")

for name, source_text in (
    ("reader", text),
    ("collector", collector_text),
):
    for forbidden in (
        "TyperetLogger.shared.info(\"",
        "TyperetLogger.shared.error(\"",
        "perf context_cache",
        "perf enter",
        "slow request start",
        "editing_context imk",
    ):
        if forbidden in source_text:
            fail(f"Do not add free-form or perf log in {name}: {forbidden}")

logger_required_snippets = {
    "events jsonl path": "events.jsonl",
    "structured info api": "func info(",
    "editing context preview": "func editingContextData(",
    "missing app context diagnostics": "func appContextMissingFields(",
}

missing_logger = [
    name for name, snippet in logger_required_snippets.items()
    if snippet not in logger_text
]
if missing_logger:
    fail(f"Missing structured logger guardrails: {', '.join(missing_logger)}")

print("Editing context reader check passed")
