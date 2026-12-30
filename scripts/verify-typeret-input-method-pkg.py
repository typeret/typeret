#!/usr/bin/env python3
"""Statically verify the typeret installer package without installing it."""

import argparse
import plistlib
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ElementTree
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PKG_IDENTIFIER = "app.typeret.inputmethod.typeret"
APP_BUNDLE_ID = "app.typeret.inputmethod.typeret"
APP_RELATIVE_PATH = Path("Library/Input Methods/TyperetInputMethod.app")
FORBIDDEN_POSTINSTALL = (
    "TISRegisterInputSource",
    "TISEnableInputSource",
    "TISSelectInputSource",
    "com.apple.HIToolbox",
    "TextInputMenuAgent",
    "imklaunchagent",
    "tccutil",
    "TCC.db",
    "x-apple.systempreferences",
)
REQUIRED_POSTINSTALL = ("lsregister", "/Library/Input Methods/TyperetInputMethod.app")


def fail(message: str) -> None:
    print(f"FAIL: {message}", file=sys.stderr)
    raise SystemExit(1)


def run(command: list[str], **kwargs) -> subprocess.CompletedProcess:
    return subprocess.run(command, text=True, capture_output=True, **kwargs)


def default_pkg_path() -> Path:
    candidates = sorted(
        (ROOT / "build/pkg").glob("TyperetInputMethod-*.pkg"),
        key=lambda path: path.stat().st_mtime,
    )
    if not candidates:
        fail("No package found under build/pkg. Run 'just package' first.")
    return candidates[-1]


def version_from_filename(pkg_path: Path) -> str:
    match = re.fullmatch(r"TyperetInputMethod-(.+)\.pkg", pkg_path.name)
    if not match:
        fail(f"Cannot derive version from package name: {pkg_path.name}")
    return match.group(1)


def iter_plist_strings(value: object):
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


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pkg", nargs="?", type=Path, help="Path to the .pkg to verify")
    parser.add_argument("--version", help="Expected package version")
    parser.add_argument(
        "--require-signature",
        action="store_true",
        help="Fail when the product package has no valid signature",
    )
    parser.add_argument(
        "--require-notarized",
        action="store_true",
        help="Fail unless the package is signed, stapled, Gatekeeper-accepted, and carries Hardened Runtime Developer ID signatures on the app and helpers",
    )
    args = parser.parse_args()
    require_signature = args.require_signature or args.require_notarized

    pkg_path = args.pkg.resolve() if args.pkg else default_pkg_path()
    if not pkg_path.is_file():
        fail(f"Package not found: {pkg_path}")
    expected_version = args.version or version_from_filename(pkg_path)

    signature = run(["pkgutil", "--check-signature", str(pkg_path)])
    if signature.returncode == 0:
        print(f"signature: {signature.stdout.strip().splitlines()[0]}")
    elif require_signature:
        fail(f"Package signature check failed: {signature.stderr.strip()}")
    else:
        print("signature: unsigned product package (allowed for local builds)")

    if args.require_notarized:
        staple = run(["xcrun", "stapler", "validate", str(pkg_path)])
        if staple.returncode != 0:
            fail(f"Package stapler validation failed: {(staple.stderr or staple.stdout).strip()}")
        gatekeeper = run(["spctl", "--assess", "--verbose=4", "--type", "install", str(pkg_path)])
        if gatekeeper.returncode != 0:
            fail(f"Gatekeeper assessment failed: {(gatekeeper.stderr or gatekeeper.stdout).strip()}")

    with tempfile.TemporaryDirectory(prefix="typeret-pkg-verify.") as tmp:
        expanded = Path(tmp) / "expanded"
        run_result = run(["pkgutil", "--expand-full", str(pkg_path), str(expanded)])
        if run_result.returncode != 0:
            fail(f"pkgutil --expand-full failed: {run_result.stderr.strip()}")

        distribution_path = expanded / "Distribution"
        if not distribution_path.is_file():
            fail("Product archive has no Distribution file")
        distribution = distribution_path.read_text(encoding="utf-8")
        if f'id="{PKG_IDENTIFIER}"' not in distribution:
            fail("Distribution does not reference the typeret package identifier")
        if f'version="{expected_version}"' not in distribution:
            fail(f"Distribution does not carry version {expected_version}")

        package_infos = sorted(expanded.glob("*.pkg/PackageInfo"))
        if len(package_infos) != 1:
            fail(f"Expected exactly one component package, found {len(package_infos)}")
        component_dir = package_infos[0].parent
        package_info = ElementTree.parse(package_infos[0]).getroot()
        if package_info.tag != "pkg-info":
            fail(f"Unexpected PackageInfo root element: {package_info.tag}")

        if package_info.get("identifier") != PKG_IDENTIFIER:
            fail(f"Unexpected package identifier: {package_info.get('identifier')}")
        if package_info.get("version") != expected_version:
            fail(
                f"Package version mismatch: expected {expected_version}, "
                f"found {package_info.get('version')}"
            )
        if package_info.get("install-location") != "/":
            fail(f"Unexpected install-location: {package_info.get('install-location')}")
        if package_info.get("relocatable") != "false":
            fail("Package must be non-relocatable so Installer keeps /Library/Input Methods")

        postinstall_path = component_dir / "Scripts/postinstall"
        if not postinstall_path.is_file():
            fail("Component package is missing postinstall")
        if not postinstall_path.stat().st_mode & 0o111:
            fail("postinstall is not executable")
        postinstall = postinstall_path.read_text(encoding="utf-8")
        for required in REQUIRED_POSTINSTALL:
            if required not in postinstall:
                fail(f"postinstall must keep LaunchServices refresh: {required}")
        for forbidden in FORBIDDEN_POSTINSTALL:
            if forbidden in postinstall:
                fail(f"postinstall must not mutate input-source or TCC state: {forbidden}")

        payload = component_dir / "Payload"
        app_path = payload / APP_RELATIVE_PATH
        if not app_path.is_dir():
            fail(f"Payload is missing {APP_RELATIVE_PATH}")
        executable = app_path / "Contents/MacOS/TyperetInputMethod"
        if not executable.is_file():
            fail("Payload app is missing Contents/MacOS/TyperetInputMethod")
        for helper_name in ("typeret-boundary-splitter",):
            helper = app_path / "Contents/MacOS" / helper_name
            if not helper.is_file():
                fail(f"Payload app is missing Contents/MacOS/{helper_name}")
            if not helper.stat().st_mode & 0o111:
                fail(f"Payload helper is not executable: {helper_name}")
        for removed_helper in ("typeret-gateway", "typeret-e4b-engine"):
            if (app_path / "Contents/MacOS" / removed_helper).exists():
                fail(f"Payload app must not bundle removed local helper: Contents/MacOS/{removed_helper}")
        if not (app_path / "Contents/MacOS/mlx.metallib").is_file():
            fail("Payload app is missing Contents/MacOS/mlx.metallib")
        for resource_name in (
            "AppIcon.icns",
            "typeret-menubar.tiff",
            "typeret-static-dictionary.bin",
            "typeret-static-dictionary.LICENSE",
            "THIRD_PARTY_LICENSES.txt",
            "typeret-terms-lexicon.json",
        ):
            if not (app_path / "Contents/Resources" / resource_name).is_file():
                fail(f"Payload app is missing Contents/Resources/{resource_name}")
        static_dictionary_path = app_path / "Contents/Resources/typeret-static-dictionary.bin"
        static_dictionary_bytes = static_dictionary_path.read_bytes()
        if len(static_dictionary_bytes) < 100_000:
            fail("Payload app static dictionary is unexpectedly small")
        if static_dictionary_bytes[:8] != b"TRDICT01":
            fail("Payload app static dictionary has an invalid header")
        dictionary_license = (app_path / "Contents/Resources/typeret-static-dictionary.LICENSE").read_text(
            encoding="utf-8"
        )
        if "Mozc" not in dictionary_license and "Google Inc." not in dictionary_license:
            fail("Payload app static dictionary license notice is missing")
        third_party_licenses = (app_path / "Contents/Resources/THIRD_PARTY_LICENSES.txt").read_text(
            encoding="utf-8"
        )
        for required_notice in ("mlx-swift", "Apple Inc.", "Niels Lohmann", "SB Intuitions", "Apache License"):
            if required_notice not in third_party_licenses:
                fail(f"Payload app THIRD_PARTY_LICENSES.txt is missing notice: {required_notice}")
        if (payload / "Library/Input Methods/TyperetIMEProbe.app").exists():
            fail("Payload must not include TyperetIMEProbe.app")
        if any(payload.glob("Applications/*")):
            fail("Payload must not install anything into /Applications")
        unexpected_top_level = {
            entry.name
            for entry in payload.iterdir()
            if entry.name not in {"Library", "private", "usr", ".DS_Store"}
        }
        if unexpected_top_level:
            fail(f"Unexpected top-level payload entries: {sorted(unexpected_top_level)}")

        with (app_path / "Contents/Info.plist").open("rb") as handle:
            app_plist = plistlib.load(handle)
        if app_plist.get("CFBundleIdentifier") != APP_BUNDLE_ID:
            fail(f"Unexpected bundle identifier: {app_plist.get('CFBundleIdentifier')}")
        if app_plist.get("CFBundleShortVersionString") != expected_version:
            fail(
                f"App version mismatch: expected {expected_version}, "
                f"found {app_plist.get('CFBundleShortVersionString')}"
            )
        if app_plist.get("CFBundleExecutable") != "TyperetInputMethod":
            fail(f"Unexpected CFBundleExecutable: {app_plist.get('CFBundleExecutable')}")
        if "TyperetWorkspaceRoot" in app_plist:
            fail("Payload Info.plist must not embed the removed TyperetWorkspaceRoot key")
        if "TyperetDevelopmentBuild" in app_plist:
            fail("Payload Info.plist must not package a development build (TyperetDevelopmentBuild)")
        for value in iter_plist_strings(app_plist):
            if "/Users/" in value or "/home/" in value:
                fail(f"Payload Info.plist must not contain a developer path: {value!r}")

        codesign = run(["codesign", "--verify", "--deep", "--strict", str(app_path)])
        if codesign.returncode != 0:
            fail(f"Payload app signature check failed: {codesign.stderr.strip()}")

        if args.require_notarized:
            for target in (
                app_path / "Contents/MacOS/typeret-boundary-splitter",
                app_path,
            ):
                strict_verify = run(["codesign", "--verify", "--strict", str(target)])
                if strict_verify.returncode != 0:
                    fail(f"Payload target signature check failed ({target.name}): {strict_verify.stderr.strip()}")
                details = run(["codesign", "-dvv", str(target)])
                if details.returncode != 0:
                    fail(f"Failed to inspect signature ({target.name}): {details.stderr.strip()}")
                info = f"{details.stdout}\n{details.stderr}"
                if "Authority=Developer ID Application:" not in info:
                    fail(f"Notarized target must be signed with Developer ID Application ({target.name})")
                if not re.search(r"^CodeDirectory .*flags=.*\bruntime\b", info, re.MULTILINE):
                    fail(f"Notarized target must enable Hardened Runtime ({target.name})")
                if not re.search(r"^Timestamp=", info, re.MULTILINE):
                    fail(f"Notarized target must carry a secure timestamp ({target.name})")

    print(f"package: {pkg_path}")
    print(f"version: {expected_version}")
    print(f"install: /{APP_RELATIVE_PATH}")
    print("Package verification passed")


if __name__ == "__main__":
    main()
