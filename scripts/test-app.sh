#!/usr/bin/env bash
# Tests the Mac app's pipeline end to end, without a microphone, a model or a Claude login: the built app takes
# recordings through its real code (Dictation.swift, the dictate.sh in its bundle, the result file and exit codes) with
# stand-ins for the speech engine and Claude (scripts/testdata/fake-ovt-apple, fake-claude). It covers a cleaned
# dictation, cleanup off, raw mode, a Claude limit with and without the on-device fallback, Apple's cleanup, a recording
# that's too short or only a few words, snippets, on-screen context (and that it's off by default), "send it", failing speech engines, and Command Mode. Pasting isn't covered (it needs Accessibility).
#
# The scripts run in a temporary HOME, and the app keeps the test's settings in a store of its own, so your logs,
# settings and licence are untouched. macOS only (a skip elsewhere).
#
#   scripts/build-app.sh && scripts/test-app.sh        (CI runs it after the build)
#   APP=/path/to/OpenVoiceType.app scripts/test-app.sh
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then
  echo "skip  the app test needs macOS"
  exit 0
fi
APP="${APP:-$REPO_DIR/app/build/VoiceToText.app}"
BINARY="$APP/Contents/MacOS/VoiceToText"
[[ -x "$BINARY" ]] || { echo "No app at $APP: run scripts/build-app.sh first." >&2; exit 1; }

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT
REPORT="$SANDBOX/report.txt"
mkdir -p "$SANDBOX/home/.local/bin" "$SANDBOX/tmp"
# A default route even with no network, as in test-dictate.sh (dictate.sh puts ~/.local/bin first on its PATH).
printf '#!/bin/sh\necho "   route to: default"\n' >"$SANDBOX/home/.local/bin/route"
chmod +x "$SANDBOX/home/.local/bin/route"

# The app's own settings, licence and usage counts don't follow HOME; the developer flag keeps them out (see
# AppSettings.store, LicenseManager.shared, UsageStats). The alarm ends a hung run: macOS has no `timeout`.
env -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME -u VTT_CONFIG -u FAKE_MODE -u FAKE_APPLE_FAIL \
  HOME="$SANDBOX/home" TMPDIR="$SANDBOX/tmp" LC_ALL=C ONLINE_CHECK=off APPLE_STATUS_TTL=0 \
  VTT_CLAUDE_BIN="$REPO_DIR/scripts/testdata/fake-claude" VTT_APPLE_HELPER="$REPO_DIR/scripts/testdata/fake-ovt-apple" \
  FAKE_APPLE_TEXT="Please send the report by Friday." \
  perl -e 'alarm 300; exec @ARGV' "$BINARY" --pipeline-selftest "$REPORT"
status=$?

if [[ ! -s "$REPORT" ]]; then
  echo "FAIL  the app wrote no report (exit $status)"
  exit 1
fi
sed -e 's/^OK   /ok    /' -e 's/^FAIL /FAIL  /' "$REPORT"
passed="$(grep -c '^OK' "$REPORT")"
failed="$(grep -c '^FAIL' "$REPORT")"
# A run that stopped half way has no failures to show: the number of checks is part of the test.
WANT=105
if ((status != 0)); then
  echo "FAIL  the app exited with $status"
  failed=$((failed + 1))
fi
if ((passed + failed < WANT)); then
  echo "FAIL  only $((passed + failed)) checks ran, want at least $WANT"
  failed=$((failed + 1))
fi
# A cancelled or failed run must not leave its Claude waiting (each stand-in exits when its stdin closes).
sleep 1
# The test's own settings store: the app empties it, and macOS can still write the empty file a moment later.
rm -f "$HOME/Library/Preferences/io.github.mahfuzur.openvoicetype.selftest.plist"
if pgrep -f "$REPO_DIR/scripts/testdata/fake-claude" >/dev/null; then
  echo "FAIL  a stand-in Claude is still running"
  failed=$((failed + 1))
else
  echo "ok    no Claude left running"
  passed=$((passed + 1))
fi
if ((failed > 0)); then
  for log in dictate.log error.log; do
    [[ -s "$SANDBOX/home/Library/Logs/voice-to-text/$log" ]] || continue
    echo "--- $log ---"
    cat "$SANDBOX/home/Library/Logs/voice-to-text/$log"
  done
fi
echo "$passed passed, $failed failed"
((failed == 0))
