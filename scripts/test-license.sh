#!/usr/bin/env bash
# Tests the app's licence client over real HTTP, without the real service or a licence: compiles
# app/Sources/VoiceToText/Licensing.swift with scripts/testdata/license-test/main.swift and runs it against
# scripts/testdata/fake-polar (activate, a key at its device limit, an unknown key, validate, deactivate, an unreachable
# service, and the manager's activate/remove). The fake refuses anything the real endpoints don't take, such as a token.
# Nothing touches the Keychain or the network beyond 127.0.0.1. Needs swiftc and python3; macOS only.
#
#   scripts/test-license.sh        (CI runs it on macOS)
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then
  echo "skipped: the licence client is part of the Mac app"
  exit 0
fi

SANDBOX="$(mktemp -d)"
server=""
trap '[[ -n "$server" ]] && kill "$server" 2>/dev/null; rm -rf "$SANDBOX"' EXIT

python3 "$REPO_DIR/scripts/testdata/fake-polar" "$SANDBOX/port" &
server=$!
for _ in $(seq 50); do
  [[ -s "$SANDBOX/port" ]] && break
  sleep 0.1
done
if [[ ! -s "$SANDBOX/port" ]]; then
  echo "the fake licence service didn't start"
  exit 1
fi

swiftc -O -o "$SANDBOX/license-test" "$REPO_DIR/app/Sources/VoiceToText/Licensing.swift" \
  "$REPO_DIR/scripts/testdata/license-test/main.swift" || exit 1
"$SANDBOX/license-test" "http://127.0.0.1:$(cat "$SANDBOX/port")"
