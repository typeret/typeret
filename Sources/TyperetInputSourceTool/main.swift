import Carbon
import Foundation

private let bundleID = "app.typeret.inputmethod.typeret"
private let inputSourceID = "app.typeret.inputmethod.typeret.Japanese"
private let romanInputSourceID = "app.typeret.inputmethod.typeret.Roman"
private let inputModeID = "com.apple.inputmethod.Japanese"
private let installedAppURL = URL(fileURLWithPath: NSHomeDirectory())
    .appendingPathComponent("Library/Input Methods/TyperetInputMethod.app")

private enum Command: String {
    case status
    case enable
    case select
}

private struct SourceState: Encodable {
    var input_source_id: String
    var bundle_id: String
    var installed_app: String
    var installed_app_exists: Bool
    var register_status: Int32?
    var enable_status: Int32?
    var select_status: Int32?
    var current_input_source_id: String?
    var installed_sources: [ListedSource]
    var enabled_sources: [ListedSource]
    var selected: Bool
    var enabled: Bool
    var selectable: Bool
    var hitoolbox_enabled: Bool
    var hitoolbox_selected: Bool
}

private struct ListedSource: Encodable {
    var id: String
    var bundle_id: String?
    var type: String?
    var localized_name: String?
    var enabled: Bool?
    var selectable: Bool?
}

private func propertyString(_ source: TISInputSource, _ key: CFString) -> String? {
    guard let pointer = TISGetInputSourceProperty(source, key) else {
        return nil
    }
    return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
}

private func propertyBool(_ source: TISInputSource, _ key: CFString) -> Bool? {
    guard let pointer = TISGetInputSourceProperty(source, key) else {
        return nil
    }
    return Unmanaged<CFBoolean>.fromOpaque(pointer).takeUnretainedValue() == kCFBooleanTrue
}

private func listSources(includeAllInstalled: Bool) -> [ListedSource] {
    guard let unmanagedList = TISCreateInputSourceList(nil, includeAllInstalled) else {
        return []
    }
    let list = unmanagedList.takeRetainedValue() as NSArray
    var sources: [ListedSource] = []
    for item in list {
        let source = item as! TISInputSource
        guard let id = propertyString(source, kTISPropertyInputSourceID),
              id.lowercased().contains("typeret") || propertyString(source, kTISPropertyBundleID) == bundleID
        else {
            continue
        }
        let bundle = propertyString(source, kTISPropertyBundleID)
        let type = propertyString(source, kTISPropertyInputSourceType)
        sources.append(ListedSource(
            id: id,
            bundle_id: bundle,
            type: type,
            localized_name: propertyString(source, kTISPropertyLocalizedName),
            enabled: propertyBool(source, kTISPropertyInputSourceIsEnabled),
            selectable: propertyBool(source, kTISPropertyInputSourceIsSelectCapable)
        ))
    }
    return sources
}

private func source(for id: String, includeAllInstalled: Bool = true) -> TISInputSource? {
    let properties = [kTISPropertyInputSourceID as String: id as CFString] as CFDictionary
    guard let unmanagedList = TISCreateInputSourceList(properties, includeAllInstalled) else {
        return nil
    }
    let list = unmanagedList.takeRetainedValue() as NSArray
    if let firstSource = list.firstObject {
        return (firstSource as! TISInputSource)
    }
    return nil
}

private func currentInputSourceID() -> String? {
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
        return nil
    }
    return propertyString(source, kTISPropertyInputSourceID)
}

private func enableTyperetInputSources(
    initiallyEnabledJapanese: Bool,
    initiallyEnabledRoman: TISInputSource?
) -> Int32? {
    let repaired = repairHitoolboxEnabledSources()
    if let romanSource = initiallyEnabledRoman {
        _ = TISDisableInputSource(romanSource)
    }
    guard let inputSource = source(for: inputSourceID) else {
        return nil
    }
    if !repaired, initiallyEnabledJapanese, propertyBool(inputSource, kTISPropertyInputSourceIsEnabled) == true {
        return nil
    }
    return TISEnableInputSource(inputSource)
}

private func registerTyperetInputSourceIfMissing() -> Int32? {
    guard source(for: inputSourceID) == nil else {
        return nil
    }
    return TISRegisterInputSource(installedAppURL as CFURL)
}

// Modern macOS stores enabled third-party IMEs in com.apple.inputsources
// (AppleEnabledThirdPartyInputSources), which is protected from direct
// third-party preference writes. On those systems, remove any split-brain typeret
// entries from com.apple.HIToolbox (AppleEnabledInputSources) so the menu bar
// does not display an unselectable ghost entry.
@discardableResult
private func repairHitoolboxEnabledSources() -> Bool {
    let mode = hitoolboxModeEntry()
    let method = hitoolboxMethodEntry()
    if usesThirdPartyInputSourcesStore() {
        let hitoolbox = hitoolboxArray(for: "AppleEnabledInputSources")
        let cleanedHitoolbox = hitoolbox.filter { ($0["Bundle ID"] as? String) != bundleID }
        if cleanedHitoolbox.count != hitoolbox.count {
            setHitoolboxArray(cleanedHitoolbox, for: "AppleEnabledInputSources")
            return true
        }
        return false
    }

    var enabled = hitoolboxArray(for: "AppleEnabledInputSources")
    var changed = false
    let filtered = enabled.filter { entry in
        guard entry["Bundle ID"] as? String == bundleID else {
            return true
        }
        return preferenceEntry(entry, matches: mode) || preferenceEntry(entry, matches: method)
    }
    if filtered.count != enabled.count {
        enabled = filtered
        changed = true
    }
    if !enabled.contains(where: { preferenceEntry($0, matches: mode) }) {
        enabled.append(mode)
        changed = true
    }
    if !enabled.contains(where: { preferenceEntry($0, matches: method) }) {
        enabled.append(method)
        changed = true
    }
    if changed {
        setHitoolboxArray(enabled, for: "AppleEnabledInputSources")
    }
    return changed
}

private func repairHitoolboxSelectedSource() {
    let mode = hitoolboxModeEntry()
    var selected = hitoolboxArray(for: "AppleSelectedInputSources")
    let filtered = selected.filter { ($0["Bundle ID"] as? String) != bundleID }
    var changed = filtered.count != selected.count
    selected = filtered
    if !selected.contains(where: { preferenceEntry($0, matches: mode) }) {
        selected.append(mode)
        changed = true
    }
    if changed {
        setHitoolboxArray(selected, for: "AppleSelectedInputSources")
    }
}

private func repairHitoolboxHistory() {
    let mode = hitoolboxModeEntry()
    var history = hitoolboxArray(for: "AppleInputSourceHistory")
    let filtered = history.filter { ($0["Bundle ID"] as? String) != bundleID }
    history = [mode] + filtered
    if history.count > 8 {
        history = Array(history.prefix(8))
    }
    setHitoolboxArray(history, for: "AppleInputSourceHistory")
}

private func hitoolboxHasEnabledTyperet() -> Bool {
    let enabled: [[String: Any]]
    if usesThirdPartyInputSourcesStore() {
        enabled = preferenceArray(for: "AppleEnabledThirdPartyInputSources", appID: thirdPartyInputSourcesAppID())
    } else {
        enabled = hitoolboxArray(for: "AppleEnabledInputSources")
    }
    return enabled.contains(where: { preferenceEntry($0, matches: hitoolboxModeEntry()) })
        && enabled.contains(where: { preferenceEntry($0, matches: hitoolboxMethodEntry()) })
}

private func hitoolboxHasSelectedTyperet() -> Bool {
    hitoolboxArray(for: "AppleSelectedInputSources")
        .contains(where: { preferenceEntry($0, matches: hitoolboxModeEntry()) })
}

private func hitoolboxModeEntry() -> [String: String] {
    [
        "Bundle ID": bundleID,
        "Input Mode": inputModeID,
        "InputSourceKind": "Input Mode"
    ]
}

private func hitoolboxMethodEntry() -> [String: String] {
    [
        "Bundle ID": bundleID,
        "InputSourceKind": "Keyboard Input Method"
    ]
}

private func hitoolboxArray(for key: String) -> [[String: Any]] {
    preferenceArray(for: key, appID: hitoolboxAppID())
}

private func setHitoolboxArray(_ array: [[String: Any]], for key: String) {
    setPreferenceArray(array, for: key, appID: hitoolboxAppID())
}

private func preferenceArray(for key: String, appID: CFString) -> [[String: Any]] {
    (CFPreferencesCopyAppValue(key as CFString, appID) as? [[String: Any]]) ?? []
}

private func setPreferenceArray(_ array: [[String: Any]], for key: String, appID: CFString) {
    CFPreferencesSetAppValue(key as CFString, array as NSArray, appID)
    CFPreferencesAppSynchronize(appID)
}

private func hitoolboxAppID() -> CFString {
    "com.apple.HIToolbox" as CFString
}

private func thirdPartyInputSourcesAppID() -> CFString {
    "com.apple.inputsources" as CFString
}

private func usesThirdPartyInputSourcesStore() -> Bool {
    CFPreferencesCopyAppValue("AppleEnabledThirdPartyInputSources" as CFString, thirdPartyInputSourcesAppID()) != nil
}

private func preferenceEntry(_ entry: [String: Any], matches expected: [String: String]) -> Bool {
    expected.allSatisfy { key, value in
        entry[key] as? String == value
    }
}

private func makeState(
    registerStatus: Int32? = nil,
    enableStatus: Int32? = nil,
    selectStatus: Int32? = nil
) -> SourceState {
    // Query enabled sources before includeAllInstalled=true; querying installed
    // sources first can populate macOS's in-process TIS mode cache and cause
    // disabled modes of an enabled parent IME to report as enabled.
    let enabled = listSources(includeAllInstalled: false)
    let installed = listSources(includeAllInstalled: true)
    let current = currentInputSourceID()
    let installedMode = installed.first { $0.id == inputSourceID }
    let enabledMode = enabled.first { $0.id == inputSourceID }
    return SourceState(
        input_source_id: inputSourceID,
        bundle_id: bundleID,
        installed_app: installedAppURL.path,
        installed_app_exists: FileManager.default.fileExists(atPath: installedAppURL.path),
        register_status: registerStatus,
        enable_status: enableStatus,
        select_status: selectStatus,
        current_input_source_id: current,
        installed_sources: installed,
        enabled_sources: enabled,
        selected: current == inputSourceID,
        enabled: enabledMode != nil,
        selectable: installedMode?.selectable == true,
        hitoolbox_enabled: hitoolboxHasEnabledTyperet(),
        hitoolbox_selected: hitoolboxHasSelectedTyperet()
    )
}

private func writeJSON(_ state: SourceState) throws {
    let data = try JSONEncoder().encode(state)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
}

private let command = Command(rawValue: CommandLine.arguments.dropFirst().first ?? "status") ?? .status
private let initiallyEnabledJapanese = source(for: inputSourceID, includeAllInstalled: false) != nil
private let initiallyEnabledRoman = source(for: romanInputSourceID, includeAllInstalled: false)

switch command {
case .status:
    try writeJSON(makeState())
case .enable:
    let registerStatus = registerTyperetInputSourceIfMissing()
    let enableStatus = enableTyperetInputSources(
        initiallyEnabledJapanese: initiallyEnabledJapanese,
        initiallyEnabledRoman: initiallyEnabledRoman
    )
    try writeJSON(makeState(registerStatus: registerStatus, enableStatus: enableStatus))
case .select:
    let registerStatus = registerTyperetInputSourceIfMissing()
    let enableStatus = enableTyperetInputSources(
        initiallyEnabledJapanese: initiallyEnabledJapanese,
        initiallyEnabledRoman: initiallyEnabledRoman
    )
    repairHitoolboxSelectedSource()
    repairHitoolboxHistory()
    let selectStatus = source(for: inputSourceID).map { TISSelectInputSource($0) }
    try writeJSON(
        makeState(
            registerStatus: registerStatus,
            enableStatus: enableStatus,
            selectStatus: selectStatus
        )
    )
}
