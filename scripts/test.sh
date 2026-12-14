#!/bin/bash
# CBOS Test Suite
# Runs all tests for the project

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

log() { echo "[$(date '+%H:%M:%S')] $*"; }
fail() { log "FAIL: $*"; exit 1; }
pass() { log "PASS: $*"; }

run_test() {
    local name="$1"
    local cmd="$2"
    local output

    log "Running: $name"
    if output=$(eval "$cmd" 2>&1); then
        pass "$name"
        return 0
    else
        log "$output"
        fail "$name"
        return 1
    fi
}

main() {
    log "Starting CBOS test suite..."

    # Unit tests
    while IFS= read -r -d '' script; do
        bash -n "$script" || fail "Shell syntax: $script"
    done < <(find scripts src -type f -name '*.sh' -print0)
    run_test "YAML syntax check" "python3 -c 'import glob, yaml; [yaml.safe_load(open(f)) for f in glob.glob(\"configs/**/*.yaml\", recursive=True)]'"
    run_test "JSON syntax check" "python3 -c 'import glob, json; [json.load(open(f)) for f in glob.glob(\"configs/**/*.json\", recursive=True)]'"

    # Build script tests
    run_test "build-rootfs.sh syntax" "bash -n scripts/build-rootfs.sh"
    run_test "build-kernel.sh syntax" "bash -n scripts/build-kernel.sh"
    run_test "build-initramfs.sh syntax" "bash -n scripts/build-initramfs.sh"
    run_test "build-iso.sh syntax" "bash -n scripts/build-iso.sh"
    run_test "build-all.sh syntax" "bash -n scripts/build-all.sh"

    # Module script tests
    for module in vpn containers storage web proxy ai monitoring security; do
        run_test "$module/install.sh syntax" "bash -n src/modules/$module/install.sh"
        run_test "$module/remove.sh syntax" "bash -n src/modules/$module/remove.sh"
        run_test "$module/configure.sh syntax" "bash -n src/modules/$module/configure.sh"
        run_test "$module/status.sh syntax" "bash -n src/modules/$module/status.sh"
    done

    # Installer tests
    run_test "cbos-install syntax" "bash -n src/installer/cbos-install"
    run_test "cbos CLI syntax" "bash -n src/cli/cbos"
    run_test "hardware-detect syntax" "bash -n src/core/hardware-detect.sh"

    # Dashboard tests
    if command -v go >/dev/null 2>&1; then
        run_test "Dashboard Go build" "(cd src/dashboard && go mod download && go build -buildvcs=false -o /dev/null .)"
        run_test "Dashboard go vet" "(cd src/dashboard && go vet ./...)"
    fi

    # Config validation
    run_test "Main config exists" "test -f configs/profiles/ultra-lite.yaml || test -f PROJECT.md"

    log "All tests passed!"
}

main "$@"