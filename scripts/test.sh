#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/ravp-tests.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -target arm64-apple-macos14.0 -module-cache-path "$work/cache" \
  native/{Project,Processes,Components,Database,WordPress,Engine,Web,Hosts,StandardPorts}.swift tests/Smoke.swift -o "$work/smoke"
"$work/smoke" "$@"
