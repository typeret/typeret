#!/usr/bin/env python3
"""Unit tests for generate-update-manifest.py."""

import hashlib
import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT_PATH = Path(__file__).resolve().parent / "generate-update-manifest.py"
SPEC = importlib.util.spec_from_file_location("generate_update_manifest", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MOD)


SAMPLE_DISTRIBUTION = """<?xml version="1.0" encoding="utf-8" standalone="yes"?>
<installer-gui-script minSpecVersion="2">
    <title>typeret</title>
    <volume-check>
        <allowed-os-versions>
            <os-version min="14.0"/>
        </allowed-os-versions>
    </volume-check>
    <pkg-ref id="app.typeret.inputmethod.typeret" version="0.2.0" onConclusion="none">#TyperetInputMethod-component.pkg</pkg-ref>
    <pkg-ref id="app.typeret.inputmethod.typeret">
        <bundle-version>
            <bundle CFBundleShortVersionString="0.2.0" CFBundleVersion="20261231090000" id="app.typeret.inputmethod.typeret" path="Library/Input Methods/TyperetInputMethod.app"/>
        </bundle-version>
    </pkg-ref>
</installer-gui-script>
"""


class GenerateUpdateManifestTests(unittest.TestCase):
    def test_parse_distribution_metadata_extracts_version_build_and_min_macos(self) -> None:
        meta = MOD.parse_distribution_metadata(SAMPLE_DISTRIBUTION)
        self.assertEqual(
            meta,
            {
                "version": "0.2.0",
                "build": "20261231090000",
                "min_macos": "14.0",
            },
        )

    def test_parse_distribution_metadata_rejects_mismatched_bundle_version(self) -> None:
        bad_xml = SAMPLE_DISTRIBUTION.replace('CFBundleShortVersionString="0.2.0"', 'CFBundleShortVersionString="0.1.0"')
        with self.assertRaises(SystemExit):
            MOD.parse_distribution_metadata(bad_xml)

    def test_validate_download_url_allowlist(self) -> None:
        self.assertEqual(
            MOD.validate_download_url("https://github.com/typeret/typeret/releases/download/v0.2.0/TyperetInputMethod-0.2.0.pkg"),
            "https://github.com/typeret/typeret/releases/download/v0.2.0/TyperetInputMethod-0.2.0.pkg",
        )
        self.assertEqual(
            MOD.validate_download_url("https://typeret.app/downloads/TyperetInputMethod-0.2.0.pkg"),
            "https://typeret.app/downloads/TyperetInputMethod-0.2.0.pkg",
        )
        for bad in (
            "http://typeret.app/downloads/TyperetInputMethod-0.2.0.pkg",
            "https://evil.example/TyperetInputMethod-0.2.0.pkg",
            "https://github.com/other/repo/releases/download/v0.2.0/TyperetInputMethod-0.2.0.pkg",
            "https://user:pass@typeret.app/downloads/TyperetInputMethod-0.2.0.pkg",
        ):
            with self.assertRaises(SystemExit, msg=f"expected rejection for {bad}"):
                MOD.validate_download_url(bad)

    def test_build_manifest_and_atomic_write(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            pkg = tmp_dir / "TyperetInputMethod-0.2.0.pkg"
            payload = b"fake-signed-pkg-bytes-for-test"
            pkg.write_bytes(payload)
            output = tmp_dir / "updates/macos/latest.json"

            manifest = MOD.build_manifest(
                pkg_path=pkg,
                release_notes="- 自動アップデート機能を追加\n- 変換精度を改善",
                published_at="2026-12-31T09:00:00Z",
                metadata={"version": "0.2.0", "build": "20261231090000", "min_macos": "14.0"},
            )
            MOD.write_json_atomically(output, manifest)

            written = json.loads(output.read_text(encoding="utf-8"))
            self.assertEqual(written["schema_version"], 1)
            self.assertEqual(written["version"], "0.2.0")
            self.assertEqual(written["build"], "20261231090000")
            self.assertEqual(written["min_macos"], "14.0")
            self.assertEqual(written["sha256"], hashlib.sha256(payload).hexdigest())
            self.assertEqual(written["size"], len(payload))
            self.assertEqual(
                written["url"],
                "https://github.com/typeret/typeret/releases/download/v0.2.0/TyperetInputMethod-0.2.0.pkg",
            )
            self.assertEqual(
                written["release_notes_url"],
                "https://github.com/typeret/typeret/releases/tag/v0.2.0",
            )

    def test_verify_spctl_assessment_rejects_unnotarized_and_override(self) -> None:
        MOD.verify_spctl_assessment_output(
            "TyperetInputMethod-0.2.0.pkg: accepted\nsource=Notarized Developer ID\norigin=Developer ID Installer: Kazunori Kajihiro (KC79NZSUM4)\n",
            0,
        )
        for bad_output in (
            "TyperetInputMethod-0.2.0.pkg: accepted\nsource=Unnotarized Developer ID\noverride=security disabled\n",
            "TyperetInputMethod-0.2.0.pkg: accepted\nsource=Unnotarized Developer ID\n",
            "TyperetInputMethod-0.2.0.pkg: accepted\nsource=Notarized Developer ID\noverride=security disabled\n",
            "TyperetInputMethod-0.2.0.pkg: accepted\nsource=Developer ID\n",
        ):
            with self.assertRaises(SystemExit, msg=f"expected rejection for {bad_output!r}"):
                MOD.verify_spctl_assessment_output(bad_output, 0)


if __name__ == "__main__":
    unittest.main()
