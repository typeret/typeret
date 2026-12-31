#!/usr/bin/env python3
"""Generate and validate the macOS auto-update manifest (latest.json) from a built .pkg."""

import argparse
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.parse
import xml.etree.ElementTree as ElementTree
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCHEMA_VERSION = 1
PACKAGE_IDENTIFIER = "app.typeret.inputmethod.typeret"
EXPECTED_TEAM_ID = "KC79NZSUM4"
MAX_PACKAGE_SIZE_BYTES = 512 * 1024 * 1024
ALLOWED_MANIFEST_HOST = "typeret.app"
ALLOWED_GITHUB_DOWNLOAD_PREFIXES = (
    "/typeret/typeret/releases/download/",
    "/typeret/typeret/releases/latest/download/",
)
ALLOWED_GITHUB_REDIRECT_HOSTS = {
    "objects.githubusercontent.com",
    "release-assets.githubusercontent.com",
    "github-releases.githubusercontent.com",
}
NUMERIC_VERSION_RE = re.compile(r"^[0-9]+(\.[0-9]+)*$")


def fail(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    raise SystemExit(2)


def default_pkg_path() -> Path:
    candidates = sorted(
        (ROOT / "build/pkg").glob("TyperetInputMethod-*.pkg"),
        key=lambda path: path.stat().st_mtime,
    )
    if not candidates:
        fail("No .pkg found under ime/build/pkg. Run 'just package' first.")
    return candidates[-1]


def is_safe_https_url(raw_url: str) -> urllib.parse.ParseResult | None:
    parsed = urllib.parse.urlparse(raw_url.strip())
    if parsed.scheme.lower() != "https":
        return None
    if parsed.username is not None or parsed.password is not None:
        return None
    if not parsed.hostname:
        return None
    if parsed.port is not None and parsed.port != 443:
        return None
    return parsed


def validate_download_url(raw_url: str) -> str:
    parsed = is_safe_https_url(raw_url)
    if parsed is None:
        fail(f"Download URL must be an HTTPS URL without credentials or custom port: {raw_url}")
    host = parsed.hostname.lower()
    if host == ALLOWED_MANIFEST_HOST:
        if not (parsed.path.startswith("/downloads/") or parsed.path.startswith("/updates/")):
            fail(f"typeret.app download URL must be under /downloads/ or /updates/: {raw_url}")
        return raw_url.strip()
    if host == "github.com":
        if not any(parsed.path.startswith(prefix) for prefix in ALLOWED_GITHUB_DOWNLOAD_PREFIXES):
            fail(f"GitHub download URL must point to typeret/typeret releases: {raw_url}")
        return raw_url.strip()
    if host in ALLOWED_GITHUB_REDIRECT_HOSTS:
        return raw_url.strip()
    fail(f"Disallowed download host: {host}")


def validate_release_notes_url(raw_url: str) -> str:
    parsed = is_safe_https_url(raw_url)
    if parsed is None:
        fail(f"release_notes_url must be a safe HTTPS URL: {raw_url}")
    host = parsed.hostname.lower()
    if host == ALLOWED_MANIFEST_HOST:
        return raw_url.strip()
    if host == "github.com" and parsed.path.startswith("/typeret/typeret/"):
        return raw_url.strip()
    fail(f"Disallowed release_notes_url host/path: {raw_url}")


def parse_distribution_metadata(distribution_xml: str) -> dict[str, str]:
    try:
        root = ElementTree.fromstring(distribution_xml)
    except ElementTree.ParseError as exc:
        fail(f"Invalid Distribution XML: {exc}")

    pkg_versions = [
        (elem.attrib.get("version") or "").strip()
        for elem in root.findall(".//pkg-ref")
        if elem.attrib.get("id") == PACKAGE_IDENTIFIER and (elem.attrib.get("version") or "").strip()
    ]
    if not pkg_versions:
        fail(f"Distribution XML missing versioned <pkg-ref id='{PACKAGE_IDENTIFIER}'>")
    if len(set(pkg_versions)) != 1:
        fail(f"Distribution XML has conflicting pkg-ref versions: {pkg_versions}")
    version = pkg_versions[0]
    if not NUMERIC_VERSION_RE.fullmatch(version):
        fail(f"Invalid version in Distribution XML: {version}")

    bundles = [
        elem
        for elem in root.findall(".//bundle")
        if elem.attrib.get("id") == PACKAGE_IDENTIFIER
    ]
    if not bundles:
        fail(f"Distribution XML missing <bundle id='{PACKAGE_IDENTIFIER}'>")

    build_versions = []
    for bundle in bundles:
        short_ver = (bundle.attrib.get("CFBundleShortVersionString") or "").strip()
        build_ver = (bundle.attrib.get("CFBundleVersion") or "").strip()
        if short_ver != version:
            fail(f"Bundle CFBundleShortVersionString ({short_ver}) != pkg-ref version ({version})")
        if not NUMERIC_VERSION_RE.fullmatch(build_ver):
            fail(f"Invalid CFBundleVersion in Distribution XML: {build_ver}")
        build_versions.append(build_ver)
    if len(set(build_versions)) != 1:
        fail(f"Conflicting CFBundleVersion entries in Distribution XML: {build_versions}")
    build = build_versions[0]

    os_versions = [
        (elem.attrib.get("min") or "").strip()
        for elem in root.findall("./volume-check/allowed-os-versions/os-version")
        if (elem.attrib.get("min") or "").strip()
    ]
    if not os_versions:
        fail("Distribution XML missing <volume-check><allowed-os-versions><os-version min='...'/>")
    min_macos = os_versions[0]
    if not NUMERIC_VERSION_RE.fullmatch(min_macos):
        fail(f"Invalid min_macos in Distribution XML: {min_macos}")

    return {
        "version": version,
        "build": build,
        "min_macos": min_macos,
    }


def extract_pkg_metadata(pkg_path: Path) -> dict[str, str]:
    with tempfile.TemporaryDirectory(prefix="typeret-manifest-") as tmp:
        expanded = Path(tmp) / "expanded"
        proc = subprocess.run(
            ["/usr/sbin/pkgutil", "--expand", str(pkg_path), str(expanded)],
            text=True,
            capture_output=True,
        )
        if proc.returncode != 0:
            fail(f"pkgutil --expand failed ({proc.returncode}): {proc.stderr.strip()}")
        distribution_path = expanded / "Distribution"
        if not distribution_path.is_file():
            fail(f"Expanded package is missing Distribution file: {pkg_path}")
        return parse_distribution_metadata(distribution_path.read_text(encoding="utf-8"))


def verify_spctl_assessment_output(output: str, exit_code: int) -> None:
    if exit_code != 0:
        fail(f"Package failed Apple Notarization assessment (spctl exited {exit_code}): {output.strip()}")
    lines = [line.strip().lower() for line in output.splitlines()]
    has_accepted = any(line == "accepted" or line.endswith(": accepted") for line in lines)
    if not has_accepted:
        fail(f"Package was not accepted by Gatekeeper (spctl): {output.strip()}")
    if any(line.startswith("override=") for line in lines):
        fail(f"Gatekeeper security override detected; cannot verify notarization: {output.strip()}")
    if not any(line == "source=notarized developer id" for line in lines):
        fail(f"Package is not notarized (missing exact 'source=Notarized Developer ID'): {output.strip()}")


def verify_pkg_notarized(pkg_path: Path, expected_team_id: str = EXPECTED_TEAM_ID) -> None:
    sig_proc = subprocess.run(
        ["/usr/sbin/pkgutil", "--check-signature", str(pkg_path)],
        text=True,
        capture_output=True,
    )
    sig_out = "\n".join(part for part in (sig_proc.stdout, sig_proc.stderr) if part)
    if sig_proc.returncode != 0:
        fail(f"pkgutil --check-signature failed ({sig_proc.returncode}): {sig_out.strip()}")
    lines = [line.strip() for line in sig_out.splitlines()]
    if not any(
        line.startswith("Status:")
        and "signed by a developer certificate issued by Apple for distribution" in line
        for line in lines
    ):
        fail("Package is not signed with a Developer ID Installer certificate for distribution")
    team_suffix = f"({expected_team_id})"
    if not any("Developer ID Installer:" in line and line.endswith(team_suffix) for line in lines):
        fail(f"Package signing Team ID does not match {expected_team_id}")

    spctl_proc = subprocess.run(
        ["/usr/sbin/spctl", "--assess", "-vv", "--type", "install", str(pkg_path)],
        text=True,
        capture_output=True,
    )
    spctl_out = "\n".join(part for part in (spctl_proc.stdout, spctl_proc.stderr) if part)
    verify_spctl_assessment_output(spctl_out, spctl_proc.returncode)


def compute_sha256_and_size(pkg_path: Path) -> tuple[str, int]:
    hasher = hashlib.sha256()
    total = 0
    with pkg_path.open("rb") as file:
        while True:
            chunk = file.read(64 * 1024)
            if not chunk:
                break
            total += len(chunk)
            hasher.update(chunk)
    if total <= 0 or total > MAX_PACKAGE_SIZE_BYTES:
        fail(f"Package size out of bounds: {total} bytes")
    return hasher.hexdigest(), total


def build_manifest(
    *,
    pkg_path: Path,
    download_url: str | None = None,
    release_notes: str | None = None,
    release_notes_url: str | None = None,
    published_at: str | None = None,
    require_notarized: bool = False,
    metadata: dict[str, str] | None = None,
) -> dict[str, object]:
    if not pkg_path.is_file():
        fail(f"Package file does not exist: {pkg_path}")
    if require_notarized:
        verify_pkg_notarized(pkg_path)

    meta = metadata if metadata is not None else extract_pkg_metadata(pkg_path)
    version = meta["version"]
    build = meta["build"]
    min_macos = meta["min_macos"]
    sha256_hex, size_bytes = compute_sha256_and_size(pkg_path)

    resolved_url = validate_download_url(
        download_url
        or f"https://github.com/typeret/typeret/releases/download/v{version}/TyperetInputMethod-{version}.pkg"
    )
    resolved_notes_url = (
        validate_release_notes_url(release_notes_url)
        if release_notes_url
        else f"https://github.com/typeret/typeret/releases/tag/v{version}"
    )
    resolved_published_at = (
        published_at.strip()
        if published_at
        else datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")
    )

    manifest: dict[str, object] = {
        "schema_version": SCHEMA_VERSION,
        "version": version,
        "build": build,
        "min_macos": min_macos,
        "published_at": resolved_published_at,
        "url": resolved_url,
        "sha256": sha256_hex,
        "size": size_bytes,
    }
    if release_notes is not None and release_notes.strip():
        manifest["release_notes"] = release_notes.strip()
    if resolved_notes_url:
        manifest["release_notes_url"] = resolved_notes_url
    return manifest


def write_json_atomically(output_path: Path, payload: dict[str, object]) -> None:
    output_path.parent.mkdir(parents=True, exist_ok=True)
    serialized = json.dumps(payload, ensure_ascii=False, indent=2) + "\n"
    fd, tmp_name = tempfile.mkstemp(prefix=f".{output_path.name}.", dir=str(output_path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as file:
            file.write(serialized)
        os.chmod(tmp_name, 0o644)
        os.replace(tmp_name, output_path)
    finally:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Generate macOS auto-update manifest (latest.json) from a built .pkg.")
    parser.add_argument("--pkg", type=Path, help="Path to TyperetInputMethod-<version>.pkg (defaults to newest in ime/build/pkg)")
    parser.add_argument("--output", type=Path, required=True, help="Output path for latest.json")
    parser.add_argument("--url", help="Override HTTPS download URL")
    parser.add_argument("--release-notes", help="Inline release notes summary")
    parser.add_argument("--release-notes-file", type=Path, help="Read release notes text from file")
    parser.add_argument("--release-notes-url", help="Override HTTPS release notes URL")
    parser.add_argument("--published-at", help="ISO-8601 UTC timestamp (defaults to now)")
    parser.add_argument("--require-notarized", action="store_true", help="Fail unless the .pkg is signed with Developer ID Installer (KC79NZSUM4) and notarized")
    args = parser.parse_args(argv)

    pkg_path = args.pkg if args.pkg is not None else default_pkg_path()
    notes = args.release_notes
    if args.release_notes_file is not None:
        notes = args.release_notes_file.read_text(encoding="utf-8")

    manifest = build_manifest(
        pkg_path=pkg_path,
        download_url=args.url,
        release_notes=notes,
        release_notes_url=args.release_notes_url,
        published_at=args.published_at,
        require_notarized=args.require_notarized,
    )
    write_json_atomically(args.output, manifest)
    print(args.output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
