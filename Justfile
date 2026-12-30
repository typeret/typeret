set shell := ["bash", "-eu", "-o", "pipefail", "-c"]

# Show available tasks.
default:
    @just --list

# Run all checks available on this host.
check:
    just check-offline
    if [ "$(uname -s)" = "Darwin" ]; then just check-macos; fi
    git diff --check

# Hermetic offline checks (Python stdlib guardrails, static dictionary, pkg verifier).
check-offline:
    python3 scripts/test-static-dictionary.py -v
    python3 scripts/test-verify-pkg.py -v
    python3 scripts/test-generate-update-manifest.py -v
    python3 scripts/test-install-script-guardrails.py
    python3 scripts/test-typeret-editing-context-reader.py
    python3 scripts/test-typeret-input-controller-imk-hooks.py

# macOS Swift tests, headless simulation E2E, plist invariants, and installer package check.
check-macos: test-core e2e-sim test-input-source-plist test-pkg

# Run Swift core unit tests.
test-core:
    TYPERET_STATIC_DICTIONARY_PATH="$PWD/Resources/typeret-static-dictionary.bin" TYPERET_TERMS_LEXICON_PATH="$PWD/Resources/typeret-terms-lexicon.json" scripts/swift-package.sh run typeret-core-tests

# Build the headless IME simulation harness.
build-harness:
    scripts/swift-package.sh build --product typeret-ime-harness

# Build the macOS input source diagnostic/enable/select tool.
build-input-source-tool:
    scripts/swift-package.sh build -c debug --product typeret-input-source-tool

# Create a stable local code signing identity for Accessibility-backed context.
setup-codesign-identity:
    scripts/setup-typeret-codesign-identity.sh

# Register and enable the installed typeret input source.
enable-input-source: build-input-source-tool
    .build/debug/typeret-input-source-tool enable

# Select typeret Japanese as the current input source.
select-input-source: enable-input-source
    .build/debug/typeret-input-source-tool select

# Build, install, register, and enable typeret for first-time setup or repair.
setup: build enable-input-source

# Build TyperetInputMethod.app without installing it.
build-only:
    scripts/build-typeret-input-method.sh

# Install the latest built TyperetInputMethod.app into ~/Library/Input Methods.
install:
    scripts/install-typeret-input-method.sh

# Build and install TyperetInputMethod.app without changing input source settings.
build: build-only install

# Build the release installer package (.pkg, installs to /Library/Input Methods).
package:
    scripts/package-typeret-input-method-pkg.sh

# Statically verify the installer package without installing it.
test-pkg: package
    scripts/verify-typeret-input-method-pkg.py

# Generate the macOS auto-update manifest (latest.json) from the built .pkg.
update-manifest output="build/pkg/latest.json":
    python3 scripts/generate-update-manifest.py --output "{{output}}"

# Reset typeret input sources (requires explicit confirmation).
reset:
    TYPERET_RESET_CONFIRM=delete-typeret scripts/reset-typeret-input-method.sh

# Reset typeret input sources, then rebuild and register them.
reset-reinstall: reset setup

# Verify input-source Info.plist invariants without touching macOS registration state.
test-input-source-plist: build-only
    scripts/test-typeret-input-source-plist.py

# Verify IMK controller hooks stay intact.
test-input-controller-imk-hooks:
    scripts/test-typeret-input-controller-imk-hooks.py

# Verify editing context lookup stays safe for synchronous Enter handling.
test-editing-context-reader:
    scripts/test-typeret-editing-context-reader.py

# Verify build/install/package scripts preserve input-source and TCC guardrails.
test-install-script-guardrails:
    scripts/test-install-script-guardrails.py

# Verify the bundled Mozc-derived static dictionary.
test-static-dictionary:
    python3 scripts/test-static-dictionary.py -v

# Run unit tests for the .pkg verifier.
test-verify-pkg:
    python3 scripts/test-verify-pkg.py -v

# Run headless IME simulation E2E.
e2e-sim: build-harness
    scripts/run-ime-sim-e2e.sh

# Tail development IME structured logs.
log:
    scripts/typeret-log.py --follow

# Print the current IME config.
config:
    cat "$HOME/.config/typeret/config.json"
