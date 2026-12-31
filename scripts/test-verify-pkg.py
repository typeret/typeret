#!/usr/bin/env python3
"""Unit tests for scripts/verify-typeret-input-method-pkg.py."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts/verify-typeret-input-method-pkg.py"
_SPEC = importlib.util.spec_from_file_location("verify_typeret_pkg", SCRIPT)
assert _SPEC and _SPEC.loader
mod = importlib.util.module_from_spec(_SPEC)
sys.modules["verify_typeret_pkg"] = mod
_SPEC.loader.exec_module(mod)

PKG_ID = "app.typeret.inputmethod.typeret"
APP_BUNDLE_ID = "app.typeret.inputmethod.typeret"
APP_REL = Path("Library/Input Methods/TyperetInputMethod.app")


def _write_fixture(expanded: Path, version: str = "1.0.0") -> None:
    (expanded / "component.pkg").mkdir(parents=True, exist_ok=True)
    (expanded / "Distribution").write_text(
        f'<?xml version="1.0" encoding="utf-8"?>\n'
        f'<installer-gui-script minSpecVersion="2">\n'
        f'  <title>typeret</title>\n'
        f'  <welcome file="welcome.html" mime-type="text/html"/>\n'
        f'  <conclusion file="conclusion.html" mime-type="text/html"/>\n'
        f'  <background file="background.png" mime-type="image/png" alignment="bottomleft" scaling="none"/>\n'
        f'  <background-darkAqua file="background.png" mime-type="image/png" alignment="bottomleft" scaling="none"/>\n'
        f'  <volume-check><allowed-os-versions><os-version min="14.0"/></allowed-os-versions></volume-check>\n'
        f'  <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>\n'
        f'  <options customize="never" require-scripts="false" rootVolumeOnly="true" hostArchitectures="arm64"/>\n'
        f'  <pkg-ref id="{PKG_ID}" version="{version}" onConclusion="none" installKBytes="42000">#component.pkg</pkg-ref>\n'
        f"</installer-gui-script>\n",
        encoding="utf-8",
    )
    res_dir = expanded / "Resources"
    res_dir.mkdir(parents=True, exist_ok=True)
    (res_dir / "welcome.html").write_text('<html lang="ja"><body>typeret ようこそ</body></html>', encoding="utf-8")
    (res_dir / "conclusion.html").write_text('<html lang="ja"><body>typeret 完了</body></html>', encoding="utf-8")
    (res_dir / "background.png").write_bytes(b"\x89PNG\r\n\x1a\n" + b"\x00" * 16)

    (expanded / "component.pkg/PackageInfo").write_text(
        f'<?xml version="1.0" encoding="utf-8"?>\n'
        f'<pkg-info identifier="{PKG_ID}" version="{version}" install-location="/" relocatable="false">\n'
        f'  <payload numberOfFiles="1" installKBytes="1"/>\n'
        f"</pkg-info>\n",
        encoding="utf-8",
    )
    scripts = expanded / "component.pkg/Scripts"
    scripts.mkdir(parents=True)
    preinstall = scripts / "preinstall"
    preinstall.write_text(
        "#!/bin/sh\n"
        "APP_DEST='/Library/Input Methods/TyperetInputMethod.app'\n"
        ": > \"$INSTALLER_TEMP/typeret_fresh_install\"\n"
        "# CFBundleIdentifier\n",
        encoding="utf-8",
    )
    preinstall.chmod(0o755)
    postinstall = scripts / "postinstall"
    postinstall.write_text(
        "#!/bin/sh\n"
        'LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"\n'
        'APP_DEST="/Library/Input Methods/TyperetInputMethod.app"\n'
        '/usr/bin/codesign --verify --deep --strict "$APP_DEST"\n'
        '"$LSREGISTER" -f "$APP_DEST"\n'
        '"$APP_DEST/Contents/MacOS/TyperetInputMethod" --refresh-system-input-sources\n'
        '/bin/launchctl asuser 501 /usr/bin/sudo -Hu user "$APP_DEST/Contents/MacOS/TyperetInputMethod" --register-input-source\n'
        '/bin/launchctl asuser 501 /usr/bin/sudo -Hu user "$APP_DEST/Contents/MacOS/TyperetInputMethod" --check-input-source-enabled\n'
        '/bin/launchctl asuser 501 /usr/bin/sudo -Hu user /usr/bin/open "$APP_DEST/Contents/Helpers/TyperetSetup.app"\n',
        encoding="utf-8",
    )
    postinstall.chmod(0o755)

    app = expanded / "component.pkg/Payload" / APP_REL
    (app / "Contents/MacOS").mkdir(parents=True)
    (app / "Contents/Resources").mkdir(parents=True)
    for name in ("TyperetInputMethod", "typeret-boundary-splitter"):
        p = app / "Contents/MacOS" / name
        if name == "TyperetInputMethod":
            p.write_bytes(
                b"#!/bin/sh\n# --refresh-system-input-sources --register-input-source "
                b"--check-input-source-enabled --uninstall-system\nexit 0\n"
            )
        else:
            p.write_bytes(b"#!/bin/sh\nexit 0\n")
        p.chmod(0o755)
    setup_app = app / "Contents/Helpers/TyperetSetup.app"
    (setup_app / "Contents/MacOS").mkdir(parents=True)
    (setup_app / "Contents/Resources").mkdir(parents=True)
    setup_exec = setup_app / "Contents/MacOS/TyperetSetup"
    setup_exec.write_bytes(b"#!/bin/sh\nexit 0\n")
    setup_exec.chmod(0o755)
    (setup_app / "Contents/Resources/AppIcon.icns").write_bytes(b"data")
    setup_plist = {
        "CFBundleIdentifier": "app.typeret.setup",
        "CFBundleShortVersionString": version,
        "CFBundleExecutable": "TyperetSetup",
        "LSMinimumSystemVersion": "14.0",
    }
    with (setup_app / "Contents/Info.plist").open("wb") as handle:
        plistlib.dump(setup_plist, handle)
    (app / "Contents/MacOS/mlx.metallib").write_bytes(b"metal")
    for name in ("AppIcon.icns", "typeret-menubar.tiff"):
        (app / "Contents/Resources" / name).write_bytes(b"data")
    static_bin = app / "Contents/Resources/typeret-static-dictionary.bin"
    static_bin.write_bytes(b"TRDICT01" + b"\x00" * 100_000)
    (app / "Contents/Resources/typeret-static-dictionary.LICENSE").write_text(
        "Copyright Google Inc. Mozc dictionary license\n", encoding="utf-8"
    )
    (app / "Contents/Resources/THIRD_PARTY_LICENSES.txt").write_text(
        "mlx-swift MIT\nCopyright © 2023 Apple Inc.\nCopyright (c) 2013-2022 Niels Lohmann\nCopyright (c) 2025 SB Intuitions\nApache License 2.0\n",
        encoding="utf-8",
    )
    (app / "Contents/Resources/typeret-terms-lexicon.json").write_text(
        '{"ja_common_c":[],"ja_common_a":[],"ja_proper":[]}\n', encoding="utf-8"
    )
    splitter_model_dir = app / "Contents/Resources/boundary-splitter"
    splitter_model_dir.mkdir(parents=True)
    (splitter_model_dir / "mlx_splitter.safetensors").write_bytes(b"safetensors")
    (splitter_model_dir / "mlx_splitter_meta.json").write_text('{"trigger_len":30}\n', encoding="utf-8")
    (splitter_model_dir / "tokenizer.json").write_text('{"version":"1.0"}\n', encoding="utf-8")
    plist = {
        "CFBundleIdentifier": APP_BUNDLE_ID,
        "CFBundleShortVersionString": version,
        "CFBundleExecutable": "TyperetInputMethod",
    }
    with (app / "Contents/Info.plist").open("wb") as handle:
        plistlib.dump(plist, handle)


class VerifyPackageTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.template = self.tmp / "template"
        _write_fixture(self.template, "1.0.0")
        self.signature_rc = 1
        self.signature_stdout = ""
        self.signature_stderr = "unsigned"
        self.staple_rc = 0
        self.staple_stderr = "staple failed"
        self.spctl_rc = 0
        self.spctl_stderr = "rejected"
        self.codesign_rc = 0
        self.codesign_stderr = "bad signature"
        self.codesign_dvv_stderr = (
            "CodeDirectory v=20500 size=1000 flags=0x10000(runtime)\n"
            "Authority=Developer ID Application: Test Dev (TEAMID1234)\n"
            "Timestamp=Dec 30, 2026 at 12:00:00\n"
        )
        self.expand_rc = 0
        self.expand_stderr = "expand failed"
        self.variant_dir: Path | None = None
        self.pkg_path = self.tmp / "TyperetInputMethod-1.0.0.pkg"
        self.pkg_path.write_bytes(b"pkg")
        self._variant_counter = 0

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def make_variant(self, mutate=None, version: str = "1.0.0") -> Path:
        self._variant_counter += 1
        dst = self.tmp / f"variant-{self._variant_counter}"
        shutil.copytree(self.template, dst)
        if mutate is not None:
            mutate(dst)
        self.variant_dir = dst
        return dst

    def run_verify(self, *extra: str, pkg_path: Path | None = None) -> tuple[int, str, str]:
        pkg = pkg_path or self.pkg_path
        if self.variant_dir is None:
            self.make_variant()

        def fake_run(command: list[str], **kwargs):
            if command[:2] == ["pkgutil", "--check-signature"]:
                return subprocess.CompletedProcess(
                    command,
                    self.signature_rc,
                    stdout=self.signature_stdout,
                    stderr=self.signature_stderr,
                )
            if command[:2] == ["pkgutil", "--expand-full"]:
                if self.expand_rc == 0 and self.variant_dir is not None:
                    shutil.copytree(self.variant_dir, Path(command[3]))
                return subprocess.CompletedProcess(
                    command, self.expand_rc, stdout="", stderr=self.expand_stderr
                )
            if command[:3] == ["xcrun", "stapler", "validate"]:
                return subprocess.CompletedProcess(
                    command, self.staple_rc, stdout="", stderr=self.staple_stderr
                )
            if command and command[0] == "spctl":
                return subprocess.CompletedProcess(
                    command, self.spctl_rc, stdout="", stderr=self.spctl_stderr
                )
            if command and command[0] == "codesign":
                if "-dvv" in command:
                    return subprocess.CompletedProcess(
                        command, self.codesign_rc, stdout="", stderr=self.codesign_dvv_stderr
                    )
                return subprocess.CompletedProcess(
                    command, self.codesign_rc, stdout="", stderr=self.codesign_stderr
                )
            raise AssertionError(f"unexpected command: {command}")

        out = io.StringIO()
        err = io.StringIO()
        argv = ["verify-typeret-input-method-pkg.py", str(pkg), *extra]
        with mock.patch.object(mod, "run", side_effect=fake_run), \
             mock.patch.object(sys, "argv", argv), \
             contextlib.redirect_stdout(out), \
             contextlib.redirect_stderr(err):
            try:
                mod.main()
                code = 0
            except SystemExit as exc:
                code = int(exc.code) if isinstance(exc.code, int) else 1
        return code, out.getvalue(), err.getvalue()

    def assert_fails(self, expected: str, *extra: str) -> None:
        code, _out, err = self.run_verify(*extra)
        self.assertEqual(code, 1, f"expected failure containing {expected!r}, stderr={err!r}")
        self.assertIn(expected, err)

    def test_success_unsigned_and_required_signature(self) -> None:
        self.signature_rc = 0
        self.signature_stdout = "Package is signed\n"
        code, out, err = self.run_verify("--require-signature")
        self.assertEqual(code, 0, err)
        self.assertIn("signature: Package is signed", out)
        self.assertIn("Package verification passed", out)

        self.signature_rc = 1
        code, out, err = self.run_verify()
        self.assertEqual(code, 0, err)
        self.assertIn("unsigned product package", out)

    def test_signature_requirement_and_expand_failures(self) -> None:
        self.signature_rc = 1
        self.assert_fails("Package signature check failed", "--require-signature")
        self.expand_rc = 1
        self.assert_fails("pkgutil --expand-full failed")

    def test_package_path_version_and_helpers(self) -> None:
        self.assertEqual(mod.version_from_filename(Path("TyperetInputMethod-1.2.3.pkg")), "1.2.3")
        with self.assertRaises(SystemExit):
            mod.version_from_filename(Path("wrongname.pkg"))
        values = list(
            mod.iter_plist_strings(
                {"Key": ["a", {"Nested": "b"}], "Num": 1, "List": [("c",)]}
            )
        )
        self.assertEqual(values, ["Key", "a", "Nested", "b", "Num", "List", "c"])

        code, _out, err = self.run_verify(pkg_path=self.tmp / "missing.pkg")
        self.assertEqual(code, 1)
        self.assertIn("Package not found", err)

        bad_name = self.tmp / "badname.pkg"
        bad_name.write_bytes(b"pkg")
        code, _out, err = self.run_verify(pkg_path=bad_name)
        self.assertEqual(code, 1)
        self.assertIn("Cannot derive version", err)

        explicit_ok = self.tmp / "badname2.pkg"
        explicit_ok.write_bytes(b"pkg")
        code, _out, err = self.run_verify("--version", "1.0.0", pkg_path=explicit_ok)
        self.assertEqual(code, 0, err)

    def test_default_pkg_path_behavior(self) -> None:
        fake_root = self.tmp / "repo"
        pkg_dir = fake_root / "build/pkg"
        pkg_dir.mkdir(parents=True)
        with mock.patch.object(mod, "ROOT", fake_root):
            with self.assertRaises(SystemExit) as ctx:
                mod.default_pkg_path()
            self.assertEqual(ctx.exception.code, 1)
            old = pkg_dir / "TyperetInputMethod-1.0.0.pkg"
            new = pkg_dir / "TyperetInputMethod-2.0.0.pkg"
            old.write_bytes(b"old")
            new.write_bytes(b"new")
            os.utime(old, (100, 100))
            os.utime(new, (200, 200))
            self.assertEqual(mod.default_pkg_path(), new)

    def test_distribution_and_component_layout_failures(self) -> None:
        self.make_variant(lambda d: (d / "Distribution").unlink())
        self.assert_fails("no Distribution file")

        def drop_identifier(d: Path):
            p = d / "Distribution"
            p.write_text(p.read_text(encoding="utf-8").replace(PKG_ID, "other.pkg"), encoding="utf-8")

        self.make_variant(drop_identifier)
        self.assert_fails("does not reference the typeret package identifier")

        def wrong_dist_version(d: Path):
            p = d / "Distribution"
            p.write_text(p.read_text(encoding="utf-8").replace('version="1.0.0"', 'version="9.9.9"'), encoding="utf-8")

        self.make_variant(wrong_dist_version)
        self.assert_fails("does not carry version 1.0.0")

        def wrong_arch(d: Path):
            p = d / "Distribution"
            p.write_text(p.read_text(encoding="utf-8").replace('hostArchitectures="arm64"', 'hostArchitectures="x86_64"'), encoding="utf-8")

        self.make_variant(wrong_arch)
        self.assert_fails("hostArchitectures=arm64")

        def root_level_allowed_os(d: Path):
            p = d / "Distribution"
            p.write_text(
                p.read_text(encoding="utf-8").replace(
                    '<volume-check><allowed-os-versions><os-version min="14.0"/></allowed-os-versions></volume-check>',
                    '<allowed-os-versions><os-version min="14.0"/></allowed-os-versions>',
                ),
                encoding="utf-8",
            )

        self.make_variant(root_level_allowed_os)
        self.assert_fails("nested inside <volume-check>")

        self.make_variant(lambda d: (d / "Resources/conclusion.html").unlink())
        self.assert_fails("missing Resources/conclusion.html")

        def add_en_lproj(d: Path):
            (d / "Resources/en.lproj").mkdir(parents=True)
            (d / "Resources/en.lproj/welcome.html").write_text('<html lang="en"><body>typeret</body></html>', encoding="utf-8")

        self.make_variant(add_en_lproj)
        self.assert_fails("Japanese-only")

        self.make_variant(lambda d: (d / "Resources/background.png").write_bytes(b"NOTPNG"))
        self.assert_fails("not a valid PNG")

        def two_components(d: Path):
            shutil.copytree(d / "component.pkg", d / "component2.pkg")

        self.make_variant(two_components)
        self.assert_fails("Expected exactly one component package")

        def zero_components(d: Path):
            shutil.rmtree(d / "component.pkg")

        self.make_variant(zero_components)
        self.assert_fails("Expected exactly one component package")

    def test_package_info_failures(self) -> None:
        def mutate_pkg_info(repl_old: str, repl_new: str):
            def mutate(d: Path):
                p = d / "component.pkg/PackageInfo"
                p.write_text(p.read_text(encoding="utf-8").replace(repl_old, repl_new), encoding="utf-8")
            return mutate

        def wrong_root_tag(d: Path):
            p = d / "component.pkg/PackageInfo"
            p.write_text(
                p.read_text(encoding="utf-8")
                .replace("<pkg-info", "<not-pkg-info")
                .replace("</pkg-info>", "</not-pkg-info>"),
                encoding="utf-8",
            )

        self.make_variant(wrong_root_tag)
        self.assert_fails("Unexpected PackageInfo root element")

        self.make_variant(mutate_pkg_info(f'identifier="{PKG_ID}"', 'identifier="wrong.id"'))
        self.assert_fails("Unexpected package identifier")

        self.make_variant(mutate_pkg_info('version="1.0.0"', 'version="2.0.0"'))
        self.assert_fails("Package version mismatch")

        self.make_variant(mutate_pkg_info('install-location="/"', 'install-location="/Applications"'))
        self.assert_fails("Unexpected install-location")

        self.make_variant(mutate_pkg_info('relocatable="false"', 'relocatable="true"'))
        self.assert_fails("Package must be non-relocatable")

    def test_postinstall_failures(self) -> None:
        def rm_preinstall(d: Path):
            (d / "component.pkg/Scripts/preinstall").unlink()

        self.make_variant(rm_preinstall)
        self.assert_fails("missing preinstall")

        def non_exec_preinstall(d: Path):
            (d / "component.pkg/Scripts/preinstall").chmod(0o644)

        self.make_variant(non_exec_preinstall)
        self.assert_fails("preinstall is not executable")

        def rm_postinstall(d: Path):
            (d / "component.pkg/Scripts/postinstall").unlink()

        self.make_variant(rm_postinstall)
        self.assert_fails("missing postinstall")

        def non_exec_postinstall(d: Path):
            (d / "component.pkg/Scripts/postinstall").chmod(0o644)

        self.make_variant(non_exec_postinstall)
        self.assert_fails("postinstall is not executable")

        def missing_required(d: Path):
            p = d / "component.pkg/Scripts/postinstall"
            p.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            p.chmod(0o755)

        self.make_variant(missing_required)
        self.assert_fails("postinstall is missing required action")

        for forbidden in mod.FORBIDDEN_POSTINSTALL[:2]:
            def add_forbidden(d: Path, token: str = forbidden):
                p = d / "component.pkg/Scripts/postinstall"
                p.write_text(
                    p.read_text(encoding="utf-8") + f"\n# {token}\n", encoding="utf-8"
                )
                p.chmod(0o755)

            self.make_variant(add_forbidden)
            self.assert_fails("postinstall must not mutate HIToolbox, system daemons, or TCC state")

    def test_payload_files_and_resources_failures(self) -> None:
        app_rel = Path("component.pkg/Payload") / APP_REL

        def app(d: Path) -> Path:
            return d / app_rel

        self.make_variant(lambda d: shutil.rmtree(app(d)))
        self.assert_fails("Payload is missing Library/Input Methods/TyperetInputMethod.app")

        self.make_variant(lambda d: (app(d) / "Contents/MacOS/TyperetInputMethod").unlink())
        self.assert_fails("missing Contents/MacOS/TyperetInputMethod")

        self.make_variant(
            lambda d: (app(d) / "Contents/MacOS/TyperetInputMethod").write_bytes(b"#!/bin/sh\nexit 0\n")
        )
        self.assert_fails("missing required CLI flag: --refresh-system-input-sources")

        self.make_variant(lambda d: shutil.rmtree(app(d) / "Contents/Helpers/TyperetSetup.app"))
        self.assert_fails("missing Contents/Helpers/TyperetSetup.app")

        self.make_variant(lambda d: (app(d) / "Contents/Helpers/TyperetSetup.app/Contents/MacOS/TyperetSetup").chmod(0o644))
        self.assert_fails("Payload setup helper is not executable: TyperetSetup")

        self.make_variant(lambda d: (app(d) / "Contents/MacOS/typeret-boundary-splitter").unlink())
        self.assert_fails("missing Contents/MacOS/typeret-boundary-splitter")

        def non_exec_helper(d: Path):
            (app(d) / "Contents/MacOS/typeret-boundary-splitter").chmod(0o644)

        self.make_variant(non_exec_helper)
        self.assert_fails("Payload helper is not executable: typeret-boundary-splitter")

        for removed in ("typeret-gateway", "typeret-e4b-engine"):
            def add_removed(d: Path, name: str = removed):
                p = app(d) / "Contents/MacOS" / name
                p.write_bytes(b"#!/bin/sh\n")
                p.chmod(0o755)

            self.make_variant(add_removed)
            self.assert_fails(f"must not bundle removed local helper: Contents/MacOS/{removed}")

        self.make_variant(lambda d: (app(d) / "Contents/MacOS/mlx.metallib").unlink())
        self.assert_fails("missing Contents/MacOS/mlx.metallib")

        for resource in ("AppIcon.icns", "typeret-menubar.tiff", "typeret-static-dictionary.bin"):
            self.make_variant(lambda d, r=resource: (app(d) / "Contents/Resources" / r).unlink())
            self.assert_fails(f"missing Contents/Resources/{resource}")

        def small_dict(d: Path):
            (app(d) / "Contents/Resources/typeret-static-dictionary.bin").write_bytes(
                b"TRDICT01" + b"\x00" * 10
            )

        self.make_variant(small_dict)
        self.assert_fails("static dictionary is unexpectedly small")

        def bad_header(d: Path):
            (app(d) / "Contents/Resources/typeret-static-dictionary.bin").write_bytes(
                b"BADHDR01" + b"\x00" * 100_000
            )

        self.make_variant(bad_header)
        self.assert_fails("static dictionary has an invalid header")

        def bad_license(d: Path):
            (app(d) / "Contents/Resources/typeret-static-dictionary.LICENSE").write_text(
                "no license", encoding="utf-8"
            )

        self.make_variant(bad_license)
        self.assert_fails("static dictionary license notice is missing")

        self.make_variant(lambda d: (app(d) / "Contents/Resources/THIRD_PARTY_LICENSES.txt").unlink())
        self.assert_fails("missing Contents/Resources/THIRD_PARTY_LICENSES.txt")

        def bad_third_party_license(d: Path):
            (app(d) / "Contents/Resources/THIRD_PARTY_LICENSES.txt").write_text(
                "incomplete", encoding="utf-8"
            )

        self.make_variant(bad_third_party_license)
        self.assert_fails("THIRD_PARTY_LICENSES.txt is missing notice")

        self.make_variant(
            lambda d: (app(d) / "Contents/Resources/boundary-splitter/mlx_splitter.safetensors").unlink()
        )
        self.assert_fails("missing Contents/Resources/boundary-splitter/mlx_splitter.safetensors")

        self.make_variant(
            lambda d: (app(d) / "Contents/Resources/boundary-splitter/tokenizer.json").write_bytes(b"")
        )
        self.assert_fails("boundary-splitter file is empty: tokenizer.json")

        def probe_present(d: Path):
            probe = d / "component.pkg/Payload/Library/Input Methods/TyperetIMEProbe.app"
            probe.mkdir(parents=True)
            (probe / "file").write_text("x", encoding="utf-8")

        self.make_variant(probe_present)
        self.assert_fails("Payload must not include TyperetIMEProbe.app")

        def applications_present(d: Path):
            apps = d / "component.pkg/Payload/Applications"
            apps.mkdir(parents=True)
            (apps / "Something.app").mkdir()

        self.make_variant(applications_present)
        self.assert_fails("Payload must not install anything into /Applications")

        def unexpected_top(d: Path):
            (d / "component.pkg/Payload/evil.txt").write_text("x", encoding="utf-8")

        self.make_variant(unexpected_top)
        self.assert_fails("Unexpected top-level payload entries")

    def test_info_plist_and_codesign_failures(self) -> None:
        app_rel = Path("component.pkg/Payload") / APP_REL

        def rewrite_plist(d: Path, mutate):
            plist_path = d / app_rel / "Contents/Info.plist"
            with plist_path.open("rb") as f:
                data = plistlib.load(f)
            mutate(data)
            with plist_path.open("wb") as f:
                plistlib.dump(data, f)

        self.make_variant(lambda d: rewrite_plist(d, lambda p: p.__setitem__("CFBundleIdentifier", "bad.id")))
        self.assert_fails("Unexpected bundle identifier")

        self.make_variant(lambda d: rewrite_plist(d, lambda p: p.__setitem__("CFBundleShortVersionString", "9.9.9")))
        self.assert_fails("App version mismatch")

        self.make_variant(lambda d: rewrite_plist(d, lambda p: p.__setitem__("CFBundleExecutable", "Other")))
        self.assert_fails("Unexpected CFBundleExecutable")

        self.make_variant(lambda d: rewrite_plist(d, lambda p: p.__setitem__("TyperetWorkspaceRoot", "/tmp")))
        self.assert_fails("TyperetWorkspaceRoot")

        self.make_variant(lambda d: rewrite_plist(d, lambda p: p.__setitem__("TyperetDevelopmentBuild", True)))
        self.assert_fails("TyperetDevelopmentBuild")

        self.make_variant(lambda d: rewrite_plist(d, lambda p: p.__setitem__("Note", "/Users/dev/path")))
        self.assert_fails("developer path")

        self.make_variant()
        self.codesign_rc = 1
        self.assert_fails("Payload app signature check failed")

    def test_require_notarized_checks(self) -> None:
        self.signature_rc = 0
        self.signature_stdout = "Package is signed\n"
        self.make_variant()
        code, _out, err = self.run_verify("--require-notarized")
        self.assertEqual(code, 0, err)

        self.staple_rc = 1
        self.assert_fails("Package stapler validation failed", "--require-notarized")
        self.staple_rc = 0

        self.spctl_rc = 1
        self.assert_fails("Gatekeeper assessment failed", "--require-notarized")
        self.spctl_rc = 0

        self.codesign_dvv_stderr = (
            "CodeDirectory v=20500 size=1000 flags=0x10000(runtime)\n"
            "Authority=typeret Local Code Signing\n"
            "Timestamp=Dec 30, 2026 at 12:00:00\n"
        )
        self.assert_fails("Developer ID Application", "--require-notarized")

        self.codesign_dvv_stderr = (
            "CodeDirectory v=20400 size=1000 flags=0x0(none)\n"
            "Authority=Developer ID Application: Test Dev (TEAMID1234)\n"
            "Timestamp=Dec 30, 2026 at 12:00:00\n"
        )
        self.assert_fails("Hardened Runtime", "--require-notarized")

        self.codesign_dvv_stderr = (
            "CodeDirectory v=20500 size=1000 flags=0x10000(runtime)\n"
            "Authority=Developer ID Application: Test Dev (TEAMID1234)\n"
        )
        self.assert_fails("secure timestamp", "--require-notarized")


if __name__ == "__main__":
    unittest.main(verbosity=2)
