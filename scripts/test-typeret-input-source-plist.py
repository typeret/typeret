#!/usr/bin/env python3
import plistlib
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
APP = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/tmp/typeret-input-method-build/TyperetInputMethod.app")
PLIST = APP / "Contents/Info.plist"


def fail(message: str) -> None:
    print(message, file=sys.stderr)
    raise SystemExit(1)


if not PLIST.exists():
    fail(f"Info.plist not found: {PLIST}")

with PLIST.open("rb") as file:
    info = plistlib.load(file)

if "TyperetWorkspaceRoot" in info:
    fail("Info.plist must not contain TyperetWorkspaceRoot")
if "TyperetWorkspaceRoot" in PLIST.read_text(encoding="utf-8"):
    fail("Info.plist raw content must not contain TyperetWorkspaceRoot")


def iter_plist_strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for key, child in value.items():
            if isinstance(key, str):
                yield key
            yield from iter_plist_strings(child)
    elif isinstance(value, (list, tuple)):
        for child in value:
            yield from iter_plist_strings(child)


for value in iter_plist_strings(info):
    if "/Users/" in value or "/home/" in value:
        fail(f"Info.plist must not contain a developer path: {value!r}")

bundle_id = info.get("CFBundleIdentifier")
if bundle_id != "app.typeret.inputmethod.typeret":
    fail(f"CFBundleIdentifier has an unexpected value: {bundle_id!r}")
if ".inputmethod." not in bundle_id:
    fail(f"CFBundleIdentifier must contain '.inputmethod.' for macOS TIS discovery: {bundle_id!r}")
if info.get("InputMethodConnectionName") != "app.typeret.inputmethod.typeret_Connection":
    fail(f"InputMethodConnectionName has an unexpected value: {info.get('InputMethodConnectionName')!r}")
if info.get("CFBundleIconFile") != "AppIcon":
    fail(f"CFBundleIconFile must reference AppIcon, got: {info.get('CFBundleIconFile')!r}")
if not (APP / "Contents/Resources/AppIcon.icns").is_file():
    fail("AppIcon.icns is missing from Contents/Resources")
if info.get("tsInputMethodIconFileKey") != "typeret-menubar.tiff":
    fail(f"tsInputMethodIconFileKey has an unexpected value: {info.get('tsInputMethodIconFileKey')!r}")
if not (APP / "Contents/Resources/typeret-menubar.tiff").is_file():
    fail("typeret-menubar.tiff is missing from Contents/Resources")

mode_list = (
    info.get("ComponentInputModeDict", {})
    .get("tsInputModeListKey", {})
)
visible_modes = (
    info.get("ComponentInputModeDict", {})
    .get("tsVisibleInputModeOrderedArrayKey", [])
)

japanese = mode_list.get("com.apple.inputmethod.Japanese")
if not japanese:
    fail("typeret Japanese input mode is missing")
if japanese.get("TISInputSourceID") != "app.typeret.inputmethod.typeret.Japanese":
    fail("typeret Japanese has an unexpected TISInputSourceID")
if japanese.get("tsInputModeIsVisibleKey") is not True:
    fail("typeret Japanese must be visible")
if japanese.get("tsInputModePrimaryInScriptKey") is not True:
    fail("typeret Japanese must be primary in script")
if japanese.get("TISIconIsTemplate") is not True:
    fail("typeret Japanese menu icon must be a template image")
for icon_key in (
    "tsInputModeMenuIconFileKey",
    "tsInputModeAlternateMenuIconFileKey",
    "tsInputModePaletteIconFileKey",
):
    if japanese.get(icon_key) != "typeret-menubar.tiff":
        fail(f"typeret Japanese {icon_key} has an unexpected value: {japanese.get(icon_key)!r}")

roman = mode_list.get("com.apple.inputmethod.Roman")
if not roman:
    fail("Compatibility Roman input mode is required for macOS IMK input-source stability")
if roman.get("TISInputSourceID") != "app.typeret.inputmethod.typeret.Roman":
    fail("Compatibility Roman mode has an unexpected TISInputSourceID")
if roman.get("tsInputModeIsVisibleKey") is not True:
    fail("Compatibility Roman mode must stay visible-capable for Chrome/IMK")
if roman.get("tsInputModeDefaultStateKey") is not True:
    fail("Compatibility Roman mode must keep the legacy default state for Chrome/IMK")
if roman.get("tsInputModePrimaryInScriptKey") is not False:
    fail("Compatibility Roman mode must not be primary in script")

if visible_modes != ["com.apple.inputmethod.Japanese", "com.apple.inputmethod.Roman"]:
    fail(f"Visible input modes must preserve IMK-compatible order, got: {visible_modes!r}")

for strings_path in (
    APP / "Contents/Resources/en.lproj/InfoPlist.strings",
    APP / "Contents/Resources/Japanese.lproj/InfoPlist.strings",
):
    text = strings_path.read_text(encoding="utf-8")
    forbidden = [
        "com.apple.inputmethod.Roman",
        "typeret English",
        "typeret 英数",
    ]
    found = [item for item in forbidden if item in text]
    if found:
        fail(f"{strings_path} exposes typeret English/Roman UI: {found!r}")

print("Input source plist check passed")
