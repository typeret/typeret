#!/usr/bin/env python3
import contextlib
import io
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
INSTALL_SCRIPT = ROOT / "scripts/install-typeret-input-method.sh"
BUILD_SCRIPT = ROOT / "scripts/build-typeret-input-method.sh"
SETUP_CODESIGN_SCRIPT = ROOT / "scripts/setup-typeret-codesign-identity.sh"
PACKAGE_SCRIPT = ROOT / "scripts/package-typeret-input-method-pkg.sh"
INPUT_SOURCE_TOOL = ROOT / "Sources/TyperetInputSourceTool/main.swift"


def fail(message: str) -> None:
    print(message, file=sys.stderr)
    raise SystemExit(1)


def command_text(path: Path) -> str:
    lines = []
    for line in path.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if stripped.startswith("#"):
            continue
        lines.append(line)
    return "\n".join(lines)


install_text = command_text(INSTALL_SCRIPT)
build_text = command_text(BUILD_SCRIPT)
setup_codesign_text = command_text(SETUP_CODESIGN_SCRIPT)
package_text = command_text(PACKAGE_SCRIPT)
tool_text = INPUT_SOURCE_TOOL.read_text(encoding="utf-8")

for forbidden in (
    "TISRegisterInputSource",
    "TISEnableInputSource",
    "TISSelectInputSource",
    "--register-input-source",
    "--reactivate-input-source",
    "--check-input-source-enabled",
    "--refresh-system-input-sources",
    "--uninstall-system",
    "TyperetSetup.app",
    "com.apple.HIToolbox",
    "tccutil",
    "TCC.db",
    "x-apple.systempreferences",
    "System Settings",
    "System Preferences",
):
    if forbidden in install_text:
        fail(f"Normal install must not mutate input-source, TCC, or System Settings state: {forbidden}")

if "imklaunchagent" in install_text:
    fail("Normal install must not restart imklaunchagent because it can reset the selected input source")
if "TextInputMenuAgent" in install_text:
    fail("Normal install must not restart TextInputMenuAgent")
if '"$LSREGISTER" -f "$APP_DEST"' not in install_text:
    fail("Normal install must refresh the installed bundle with lsregister -f")
if "pkill -KILL -x TyperetInputMethod" not in install_text:
    fail("Normal install must stop the exact TyperetInputMethod process with SIGKILL")
for line in install_text.splitlines():
    stripped = line.strip()
    if "TyperetInputMethod" in stripped and (
        "killall" in stripped
        or "pkill -f" in stripped
        or ("pkill" in stripped and "pkill -KILL -x TyperetInputMethod" not in stripped)
    ):
        fail("Normal install may only stop TyperetInputMethod via exact-name SIGKILL")

kill_index = install_text.find("pkill -KILL -x TyperetInputMethod")
launch_index = install_text.find('open -n -g "$APP_DEST"')
verify_index = install_text.rfind("pgrep -x TyperetInputMethod")
if launch_index == -1:
    fail("Normal install must explicitly relaunch the installed bundle with open -n -g")
if verify_index == -1 or verify_index < launch_index:
    fail("Normal install must verify TyperetInputMethod is live after the explicit relaunch")
if kill_index > launch_index:
    fail("Normal install must relaunch TyperetInputMethod after stopping the old process")
stop_text = install_text[kill_index:launch_index]
if stop_text.count("pgrep -x TyperetInputMethod") < 2 or "sleep 0.1" not in stop_text:
    fail("Normal install must wait for the old TyperetInputMethod process to disappear")
launch_text = install_text[launch_index:]
if 'TYPERET_PIDS="$(pgrep -x TyperetInputMethod || true)"' not in launch_text:
    fail("Normal install must capture and verify the relaunched TyperetInputMethod process")
for required in (
    "Failed to stop the old TyperetInputMethod process after SIGKILL.",
    "Failed to launch TyperetInputMethod from the installed bundle:",
):
    if required not in install_text:
        fail(f"Normal install must fail clearly when restart verification fails: {required}")

for forbidden in (
    "TISRegisterInputSource",
    "TISEnableInputSource",
    "TISSelectInputSource",
    "--register-input-source",
    "--reactivate-input-source",
    "--check-input-source-enabled",
    "--refresh-system-input-sources",
    "--uninstall-system",
    "com.apple.HIToolbox",
    "TextInputMenuAgent",
    "imklaunchagent",
    "tccutil",
    "TCC.db",
    "x-apple.systempreferences",
    "System Settings",
    "System Preferences",
):
    if forbidden in build_text:
        fail(f"Normal build must not touch input-source, TCC, or System Settings state: {forbidden}")

# Parse embedded Info.plist and InfoPlist.strings heredocs directly on Linux.
plist_match = re.search(
    r"cat > \"\$IME_APP/Contents/Info\.plist\" <<'PLIST'\n(.*?)\nPLIST\n",
    build_text,
    re.DOTALL,
)
if not plist_match:
    fail("Build script must embed the IME Info.plist heredoc")
try:
    embedded_plist = plistlib.loads(plist_match.group(1).encode("utf-8"))
except Exception as exc:
    fail(f"Embedded IME Info.plist is not valid plist XML: {exc}")
if embedded_plist.get("CFBundleIdentifier") != "app.typeret.inputmethod.typeret":
    fail("Embedded Info.plist has an unexpected CFBundleIdentifier")
if embedded_plist.get("InputMethodConnectionName") != "app.typeret.inputmethod.typeret_Connection":
    fail("Embedded Info.plist has an unexpected InputMethodConnectionName")
if "TyperetWorkspaceRoot" in embedded_plist:
    fail("Embedded Info.plist must not contain TyperetWorkspaceRoot")
modes = embedded_plist.get("ComponentInputModeDict", {})
mode_list = modes.get("tsInputModeListKey", {})
japanese_mode = mode_list.get("com.apple.inputmethod.Japanese", {})
roman_mode = mode_list.get("com.apple.inputmethod.Roman", {})
if japanese_mode.get("TISInputSourceID") != "app.typeret.inputmethod.typeret.Japanese":
    fail("Embedded Info.plist Japanese input source id is wrong")
if japanese_mode.get("tsInputModeIsVisibleKey") is not True or japanese_mode.get("tsInputModePrimaryInScriptKey") is not True:
    fail("Embedded Japanese input mode must be visible and primary")
if roman_mode.get("TISInputSourceID") != "app.typeret.inputmethod.typeret.Roman":
    fail("Embedded Roman compatibility input mode is missing")
if roman_mode.get("tsInputModeIsVisibleKey") is not True:
    fail("Embedded Roman mode must remain visible-capable for IMK/Chrome compatibility")
if roman_mode.get("tsInputModeDefaultStateKey") is not True or roman_mode.get("tsInputModePrimaryInScriptKey") is not False:
    fail("Embedded Roman mode must keep legacy default state and be non-primary")
if modes.get("tsVisibleInputModeOrderedArrayKey") != [
    "com.apple.inputmethod.Japanese",
    "com.apple.inputmethod.Roman",
]:
    fail("Embedded visible ordered input modes must list Japanese then Roman")

strings_blocks = re.findall(
    r"cat > \"\$IME_APP/Contents/Resources/(en|Japanese)\.lproj/InfoPlist\.strings\" <<'STRINGS'\n(.*?)\nSTRINGS\n",
    build_text,
    re.DOTALL,
)
strings_by_lang = dict(strings_blocks)
if set(strings_by_lang) != {"en", "Japanese"}:
    fail("Build script must embed both en and Japanese InfoPlist.strings heredocs")
for lang, display in (("en", "typeret Japanese"), ("Japanese", "typeret 日本語")):
    block = strings_by_lang[lang]
    if f'"com.apple.inputmethod.Japanese" = "{display}";' not in block:
        fail(f"InfoPlist.strings ({lang}) must expose only the Japanese mode display name")
    for forbidden_label in ("com.apple.inputmethod.Roman", "typeret English", "typeret 英数"):
        if forbidden_label in block:
            fail(f"InfoPlist.strings ({lang}) must not expose a Roman/English user-visible mode: {forbidden_label}")

for required in (
    "TYPERET_DEV_BUILD",
    "-DTYPERET_DEV_BUILD",
    "TyperetDevelopmentBuild",
    "TYPERET_CODESIGN_IDENTITY",
    "TYPERET_CODESIGN_HARDENED_RUNTIME",
    "typeret Local Code Signing",
    "codesign_identity_exists",
    "use_hardened_runtime",
    "Developer ID Application:",
    "--options runtime --timestamp",
    "signing typeret bundles ad-hoc. Accessibility grants may need to be re-added after rebuilds.",
    "just setup-codesign-identity",
):
    if required not in build_text:
        fail(f"Build script must support stable code signing identity fallback: {required}")

if "--deep" in build_text:
    fail("Build script must sign nested helpers inside-out instead of using deprecated --deep")

for forbidden in (
    "TISRegisterInputSource",
    "TISEnableInputSource",
    "TISSelectInputSource",
    "--register-input-source",
    "--reactivate-input-source",
    "--check-input-source-enabled",
    "--refresh-system-input-sources",
    "--uninstall-system",
    "TyperetSetup.app",
    "com.apple.HIToolbox",
    "tccutil",
    "TCC.db",
):
    if forbidden in setup_codesign_text:
        fail(f"Code signing setup must not mutate input-source or TCC state: {forbidden}")

for required in (
    "extendedKeyUsage = critical,codeSigning",
    "security import",
    "security add-trusted-cert",
    "-T /usr/bin/codesign",
):
    if required not in setup_codesign_text:
        fail(f"Code signing setup must create a trusted local code signing identity: {required}")

if "private func registerTyperetInputSourceIfMissing()" not in tool_text:
    fail("Input source tool must guard registration so select/enable do not duplicate TIS sources")
if "propertyBool(inputSource, kTISPropertyInputSourceIsEnabled) == true" not in tool_text:
    fail("Input source tool must skip TISEnableInputSource when typeret Japanese is already enabled")
if "case .select:\n    let registerStatus = registerTyperetInputSourceIfMissing()" not in tool_text:
    fail("select must use guarded registration")
if "case .enable:\n    let registerStatus = registerTyperetInputSourceIfMissing()" not in tool_text:
    fail("enable must use guarded registration")

for forbidden in (
    "TISSelectInputSource",
    "com.apple.HIToolbox",
    "TextInputMenuAgent",
    "imklaunchagent",
    "tccutil",
    "TCC.db",
):
    if forbidden in package_text:
        fail(f"Installer package must not mutate HIToolbox, system daemons, or TCC state: {forbidden}")

for required in (
    "TYPERET_DEV_BUILD=0",
    "TyperetDevelopmentBuild",
    "Library/Input Methods",
    '--install-location "/"',
    "lsregister",
    "codesign --verify --deep --strict",
    "launchctl asuser",
    "--refresh-system-input-sources",
    "--register-input-source",
    "--check-input-source-enabled",
    "Contents/Helpers/TyperetSetup.app",
    "typeret_fresh_install",
    "Distribution.xml",
    "<volume-check>",
    'hostArchitectures="arm64"',
    'enable_localSystem="true"',
    "welcome.html",
    "conclusion.html",
    "background.png",
    "pkgbuild",
    "productbuild",
    "TYPERET_PKG_SIGN_IDENTITY",
    "TYPERET_PKG_NOTARY_PROFILE",
    "verify_notarizable_app",
    "Authority=Developer ID Application:",
):
    if required not in package_text:
        fail(f"Package script is missing required behavior: {required}")

# Isolated behavioral test: copy install script into temp repo and stub external tools.
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    scripts_dir = root / "scripts"
    scripts_dir.mkdir(parents=True)
    isolated_install = scripts_dir / "install-typeret-input-method.sh"
    home = root / "home"
    home.mkdir()
    build_dir = root / "build-input"
    src_app = build_dir / "TyperetInputMethod.app"
    (src_app / "Contents/MacOS").mkdir(parents=True)
    (src_app / "Contents/MacOS/marker").write_text("new-bundle", encoding="utf-8")
    old_repo_app = root / "build/TyperetInputMethod.app"
    (old_repo_app / "Contents").mkdir(parents=True)
    (old_repo_app / "Contents/old").write_text("old", encoding="utf-8")
    stubs = root / "stubs"
    stubs.mkdir()
    lsregister_stub = stubs / "lsregister"
    state_file = root / "pgrep-state"
    calls_log = root / "calls.log"
    state_file.write_text("running", encoding="utf-8")

    def write_stub(name: str, body: str) -> None:
        path = stubs / name
        path.write_text("#!/usr/bin/env bash\n" + body, encoding="utf-8")
        path.chmod(0o755)

    write_stub("ditto", f'printf "ditto %s -> %s\\n" "$1" "$2" >> "{calls_log}"\ncp -a "$1" "$2"\n')
    write_stub("pgrep", f'if grep -q running "{state_file}"; then echo 4242; exit 0; else exit 1; fi\n')
    write_stub("pkill", f'printf "pkill %s\\n" "$*" >> "{calls_log}"\necho stopped > "{state_file}"\n')
    write_stub("open", f'printf "open %s\\n" "$*" >> "{calls_log}"\nif [ "${{STUB_OPEN_FAIL:-0}}" = "1" ]; then exit 1; fi\nif [ "${{STUB_OPEN_NOSTART:-0}}" = "1" ]; then exit 0; fi\necho running > "{state_file}"\nexit 0\n')
    write_stub("sleep", "exit 0\n")
    write_stub("lsregister", f'printf "lsregister %s\\n" "$*" >> "{calls_log}"\n')

    # The production script uses an absolute LSREGISTER path, so patch only the
    # temporary copy to point at our isolated stub.
    script_source = INSTALL_SCRIPT.read_text(encoding="utf-8")
    patched_script, replacements = re.subn(
        r"^LSREGISTER=.*$",
        f'LSREGISTER="{lsregister_stub}"',
        script_source,
        count=1,
        flags=re.MULTILINE,
    )
    if replacements != 1:
        fail("Could not patch LSREGISTER assignment in temporary install script copy")
    isolated_install.write_text(patched_script, encoding="utf-8")

    env = dict(os.environ)
    env.update(
        {
            "HOME": str(home),
            "PATH": f"{stubs}:{env.get('PATH', '')}",
            "TYPERET_IME_BUILD_DIR": str(build_dir),
        }
    )
    env.pop("STUB_OPEN_FAIL", None)
    env.pop("STUB_OPEN_NOSTART", None)

    result = subprocess.run(
        ["bash", str(isolated_install)],
        env=env,
        text=True,
        capture_output=True,
        check=False,
    )
    if result.returncode != 0:
        fail(f"Isolated normal install failed: rc={result.returncode} stdout={result.stdout!r} stderr={result.stderr!r}")
    installed = home / "Library/Input Methods/TyperetInputMethod.app"
    if (installed / "Contents/MacOS/marker").read_text(encoding="utf-8") != "new-bundle":
        fail("Isolated install did not copy the built app bundle to HOME")
    if old_repo_app.exists():
        fail("Isolated install must remove the old repo build app bundle")
    if "TyperetInputMethod is running after install" not in result.stdout:
        fail("Isolated install did not report the relaunched IME process")
    log_text = calls_log.read_text(encoding="utf-8")
    if "pkill -KILL -x TyperetInputMethod" not in log_text:
        fail("Isolated install did not SIGKILL the exact old IME process")
    if "open -n -g" not in log_text:
        fail("Isolated install did not explicitly launch the installed bundle")
    if f"lsregister -u {old_repo_app}" not in log_text:
        fail("Isolated install did not unregister the old repo bundle via LSREGISTER")
    if f"lsregister -f {installed}" not in log_text:
        fail("Isolated install did not refresh the installed bundle via LSREGISTER -f")
    for forbidden_call in ("tccutil", "HIToolbox", "TextInputMenuAgent", "imklaunchagent"):
        if forbidden_call.lower() in log_text.lower():
            fail(f"Isolated install invoked forbidden tool: {forbidden_call}")

    # Missing build artifact exits 2 without touching HOME.
    (old_repo_app / "Contents").mkdir(parents=True, exist_ok=True)
    env_missing = dict(env)
    env_missing["TYPERET_IME_BUILD_DIR"] = str(root / "missing-build")
    result_missing = subprocess.run(
        ["bash", str(isolated_install)],
        env=env_missing,
        text=True,
        capture_output=True,
        check=False,
    )
    if result_missing.returncode != 2 or "build artifact is missing" not in result_missing.stderr:
        fail(f"Isolated install missing artifact must exit 2: {result_missing.returncode} {result_missing.stderr!r}")

    # open failure propagates exit 1.
    state_file.write_text("stopped", encoding="utf-8")
    env_open_fail = dict(env)
    env_open_fail["STUB_OPEN_FAIL"] = "1"
    result_open_fail = subprocess.run(
        ["bash", str(isolated_install)],
        env=env_open_fail,
        text=True,
        capture_output=True,
        check=False,
    )
    if result_open_fail.returncode != 1 or "Failed to request launch" not in result_open_fail.stderr:
        fail(f"Isolated install open failure must exit 1: {result_open_fail.returncode} {result_open_fail.stderr!r}")

    # Launch verification failure (open succeeds but process never appears) exits 1.
    state_file.write_text("stopped", encoding="utf-8")
    env_no_start = dict(env)
    env_no_start["STUB_OPEN_NOSTART"] = "1"
    result_no_start = subprocess.run(
        ["bash", str(isolated_install)],
        env=env_no_start,
        text=True,
        capture_output=True,
        check=False,
    )
    if result_no_start.returncode != 1 or "Failed to launch TyperetInputMethod" not in result_no_start.stderr:
        fail(f"Isolated install launch verification must exit 1: {result_no_start.returncode} {result_no_start.stderr!r}")

# reset script must refuse without explicit confirmation (exit 2) and touch nothing.
with tempfile.TemporaryDirectory() as tmp:
    reset_env = dict(os.environ)
    reset_env["HOME"] = tmp
    reset_env.pop("TYPERET_RESET_CONFIRM", None)
    reset_result = subprocess.run(
        ["bash", str(ROOT / "scripts/reset-typeret-input-method.sh")],
        env=reset_env,
        text=True,
        capture_output=True,
        check=False,
    )
    if reset_result.returncode != 2 or "Refusing to reset typeret input sources" not in reset_result.stderr:
        fail(f"reset script must require TYPERET_RESET_CONFIRM=delete-typeret (exit 2): {reset_result.returncode} {reset_result.stderr!r}")

for shell_script in sorted((ROOT / "scripts").glob("*.sh")):
    syntax = subprocess.run(["bash", "-n", str(shell_script)], text=True, capture_output=True, check=False)
    if syntax.returncode != 0:
        fail(f"bash -n failed for {shell_script.name}: {syntax.stderr.strip()}")

print("Install script guardrail check passed")
