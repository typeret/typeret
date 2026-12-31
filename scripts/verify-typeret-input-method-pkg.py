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
REQUIRED_PREINSTALL = (
    'APP_DEST=\'/Library/Input Methods/TyperetInputMethod.app\'',
    "typeret_fresh_install",
    "CFBundleIdentifier",
)
REQUIRED_POSTINSTALL = (
    "lsregister",
    "/Library/Input Methods/TyperetInputMethod.app",
    "codesign --verify --deep --strict",
    "--refresh-system-input-sources",
    "launchctl asuser",
    "--register-input-source",
    "--check-input-source-enabled",
    "Contents/Helpers/TyperetSetup.app",
)
FORBIDDEN_POSTINSTALL = (
    "TISSelectInputSource",
    "com.apple.HIToolbox",
    "TextInputMenuAgent",
    "imklaunchagent",
    "tccutil",
    "TCC.db",
)
REQUIRED_INSTALLER_RESOURCES = (
    "background.png",
    "welcome.html",
    "conclusion.html",
)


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


def verify_distribution(expanded: Path, expected_version: str) -> None:
    distribution_path = expanded / "Distribution"
    if not distribution_path.is_file():
        fail("Product archive has no Distribution file")
    distribution_text = distribution_path.read_text(encoding="utf-8")
    try:
        dist_root = ElementTree.fromstring(distribution_text)
    except ElementTree.ParseError as exc:
        fail(f"Distribution XML is invalid: {exc}")

    if dist_root.tag != "installer-gui-script":
        fail(f"Unexpected Distribution root element: {dist_root.tag}")

    title = dist_root.find("title")
    if title is None or not (title.text or "").strip():
        fail("Distribution is missing <title>")

    welcome = dist_root.find("welcome")
    if welcome is None or welcome.get("file") != "welcome.html":
        fail("Distribution must configure <welcome file=\"welcome.html\"/>")

    conclusion = dist_root.find("conclusion")
    if conclusion is None or conclusion.get("file") != "conclusion.html":
        fail("Distribution must configure <conclusion file=\"conclusion.html\"/>")

    background = dist_root.find("background")
    if background is None or background.get("file") != "background.png":
        fail("Distribution must configure <background file=\"background.png\"/>")
    background_dark = dist_root.find("background-darkAqua")
    if background_dark is None or background_dark.get("file") != "background.png":
        fail("Distribution must configure <background-darkAqua file=\"background.png\"/>")

    if dist_root.find("./allowed-os-versions") is not None:
        fail("Distribution <allowed-os-versions> must be nested inside <volume-check>, not at root")
    os_versions = dist_root.findall("./volume-check/allowed-os-versions/os-version")
    if not any(el.get("min") == "14.0" for el in os_versions):
        fail("Distribution must specify <volume-check><allowed-os-versions><os-version min=\"14.0\"/></allowed-os-versions></volume-check>")

    domains = dist_root.find("domains")
    if (
        domains is None
        or domains.get("enable_localSystem") != "true"
        or domains.get("enable_anywhere") != "false"
        or domains.get("enable_currentUserHome") != "false"
    ):
        fail("Distribution must restrict domains to localSystem only for minimal installer clicks")

    options = dist_root.find("options")
    if (
        options is None
        or options.get("customize") != "never"
        or options.get("rootVolumeOnly") != "true"
        or options.get("hostArchitectures") != "arm64"
    ):
        fail("Distribution options must enforce customize=never, rootVolumeOnly=true, and hostArchitectures=arm64")

    pkg_refs = [el for el in dist_root.findall("pkg-ref") if el.get("id") == PKG_IDENTIFIER]
    if not pkg_refs:
        fail("Distribution does not reference the typeret package identifier")
    versioned_refs = [el for el in pkg_refs if el.get("version") == expected_version]
    if not versioned_refs:
        fail(f"Distribution does not carry version {expected_version}")
    if not any((el.get("installKBytes") or "").isdigit() and int(el.get("installKBytes", "0")) > 0 for el in versioned_refs):
        fail("Distribution pkg-ref must declare a positive installKBytes size")

    resources_dir = expanded / "Resources"
    if (resources_dir / "en.lproj").exists():
        fail("Installer resources must stay Japanese-only (unexpected Resources/en.lproj)")
    for rel_path in REQUIRED_INSTALLER_RESOURCES:
        resource_file = resources_dir / rel_path
        if not resource_file.is_file():
            fail(f"Product archive is missing Resources/{rel_path}")
        if rel_path.endswith(".png"):
            if resource_file.read_bytes()[:8] != b"\x89PNG\r\n\x1a\n":
                fail(f"Installer resource is not a valid PNG: Resources/{rel_path}")
        else:
            html_text = resource_file.read_text(encoding="utf-8")
            if "<html" not in html_text.lower() or "typeret" not in html_text.lower():
                fail(f"Installer HTML resource is invalid or empty: Resources/{rel_path}")
            if 'lang="ja"' not in html_text:
                fail(f"Installer HTML resource must be Japanese (lang=\"ja\"): Resources/{rel_path}")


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

        verify_distribution(expanded, expected_version)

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

        preinstall_path = component_dir / "Scripts/preinstall"
        if not preinstall_path.is_file():
            fail("Component package is missing preinstall")
        if not preinstall_path.stat().st_mode & 0o111:
            fail("preinstall is not executable")
        preinstall = preinstall_path.read_text(encoding="utf-8")
        for required in REQUIRED_PREINSTALL:
            if required not in preinstall:
                fail(f"preinstall is missing required safeguard: {required}")

        postinstall_path = component_dir / "Scripts/postinstall"
        if not postinstall_path.is_file():
            fail("Component package is missing postinstall")
        if not postinstall_path.stat().st_mode & 0o111:
            fail("postinstall is not executable")
        postinstall = postinstall_path.read_text(encoding="utf-8")
        for required in REQUIRED_POSTINSTALL:
            if required not in postinstall:
                fail(f"postinstall is missing required action: {required}")
        for forbidden in FORBIDDEN_POSTINSTALL:
            if forbidden in postinstall:
                fail(f"postinstall must not mutate HIToolbox, system daemons, or TCC state: {forbidden}")

        payload = component_dir / "Payload"
        app_path = payload / APP_RELATIVE_PATH
        if not app_path.is_dir():
            fail(f"Payload is missing {APP_RELATIVE_PATH}")
        executable = app_path / "Contents/MacOS/TyperetInputMethod"
        if not executable.is_file():
            fail("Payload app is missing Contents/MacOS/TyperetInputMethod")
        executable_bytes = executable.read_bytes()
        for required_flag in (
            b"--refresh-system-input-sources",
            b"--register-input-source",
            b"--check-input-source-enabled",
            b"--uninstall-system",
        ):
            if required_flag not in executable_bytes:
                fail(
                    "Payload TyperetInputMethod binary is missing required CLI flag: "
                    f"{required_flag.decode('ascii')}"
                )
        setup_app_path = app_path / "Contents/Helpers/TyperetSetup.app"
        if not setup_app_path.is_dir():
            fail("Payload app is missing Contents/Helpers/TyperetSetup.app")
        setup_executable = setup_app_path / "Contents/MacOS/TyperetSetup"
        if not setup_executable.is_file():
            fail("Payload setup helper is missing Contents/MacOS/TyperetSetup")
        if not setup_executable.stat().st_mode & 0o111:
            fail("Payload setup helper is not executable: TyperetSetup")
        if not (setup_app_path / "Contents/Resources/AppIcon.icns").is_file():
            fail("Payload setup helper is missing Contents/Resources/AppIcon.icns")
        with (setup_app_path / "Contents/Info.plist").open("rb") as handle:
            setup_plist = plistlib.load(handle)
        if setup_plist.get("CFBundleIdentifier") != "app.typeret.setup":
            fail(f"Unexpected setup helper bundle identifier: {setup_plist.get('CFBundleIdentifier')}")
        if setup_plist.get("CFBundleExecutable") != "TyperetSetup":
            fail(f"Unexpected setup helper CFBundleExecutable: {setup_plist.get('CFBundleExecutable')}")
        if setup_plist.get("CFBundleShortVersionString") != expected_version:
            fail(
                f"Setup helper version mismatch: expected {expected_version}, "
                f"found {setup_plist.get('CFBundleShortVersionString')}"
            )
        if setup_plist.get("LSMinimumSystemVersion") != "14.0":
            fail(f"Unexpected setup helper LSMinimumSystemVersion: {setup_plist.get('LSMinimumSystemVersion')}")
        if "InputMethodConnectionName" in setup_plist:
            fail("Setup helper must not declare InputMethodConnectionName")
        for value in iter_plist_strings(setup_plist):
            if "/Users/" in value or "/home/" in value:
                fail(f"Setup helper Info.plist must not contain a developer path: {value!r}")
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
        splitter_model_dir = app_path / "Contents/Resources/boundary-splitter"
        for model_name in ("mlx_splitter.safetensors", "mlx_splitter_meta.json", "tokenizer.json"):
            model_file = splitter_model_dir / model_name
            if not model_file.is_file():
                fail(f"Payload app is missing Contents/Resources/boundary-splitter/{model_name}")
            if model_file.stat().st_size <= 0:
                fail(f"Payload app boundary-splitter file is empty: {model_name}")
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
                setup_app_path,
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
