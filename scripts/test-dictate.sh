#!/usr/bin/env bash
# Tests dictate.sh's app contract on macOS and Linux without a microphone, Whisper or a Claude login: `refine` with
# cleanup off, the pre-started and one-shot Claude calls (scripts/testdata/fake-claude), a usage limit, offline, the
# online check, an unknown command, Apple's on-device engines (scripts/testdata/fake-ovt-apple), the server pid check,
# starting a server (scripts/testdata/fake-whisper-server) and log rotation. Runs in a temporary HOME, so your logs
# and settings are untouched.
#
#   scripts/test-dictate.sh        (CI runs it on both platforms)
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
D="$REPO_DIR/scripts/dictate.sh"
SANDBOX="$(mktemp -d)"
# The stand-in servers of the `server start:` cases are stopped too, should a failed case leave one running (by
# dictate.sh itself, which only stops a process that is its own server).
cleanup() {
  if declare -F srv >/dev/null; then srv whisper-server stop >/dev/null 2>&1; fi
  if declare -F s1 >/dev/null; then s1 s1-server stop >/dev/null 2>&1; fi
  rm -rf "$SANDBOX"
}
trap cleanup EXIT
export HOME="$SANDBOX/home" TMPDIR="$SANDBOX/tmp" XDG_RUNTIME_DIR="$SANDBOX/run"
unset XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME VTT_CONFIG
export VTT_CLAUDE_BIN="$REPO_DIR/scripts/testdata/fake-claude" VTT_QUIET=on
# No Apple helper (a build of it in the repo would otherwise be found), except in the Apple tests below.
export VTT_APPLE_HELPER=off
FAKE_APPLE="$REPO_DIR/scripts/testdata/fake-ovt-apple"
# No connection to api.anthropic.com before each fake Claude call, and a default route even with no network (stubs in
# ~/.local/bin, which dictate.sh puts first on its PATH), so the tests also pass offline; the check itself is tested
# below with the real commands. English dates for the reset-time check.
export ONLINE_CHECK=off LC_ALL=C
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\necho "default via 192.0.2.1 dev eth0"\n' > "$HOME/.local/bin/ip"
printf '#!/bin/sh\necho "   route to: default"\n' > "$HOME/.local/bin/route"
chmod +x "$HOME/.local/bin/ip" "$HOME/.local/bin/route"
mkdir -p "$HOME" "$TMPDIR" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
if [[ "$(uname -s)" == Linux ]]; then
  STATE="$XDG_RUNTIME_DIR/voice-to-text" LOGS="$HOME/.local/state/voice-to-text"
else
  STATE="$TMPDIR/voice-to-text" LOGS="$HOME/Library/Logs/voice-to-text"
fi

passed=0 failed=0
check() {
  if [[ "$2" == "$3" ]]; then
    echo "ok    $1"
    passed=$((passed + 1))
  else
    echo "FAIL  $1: got [$2], want [$3]"
    failed=$((failed + 1))
  fi
}
json() { perl -MJSON::PP -0777 -ne "print decode_json(\$_)->{$1}" "$2"; }
mode() { perl -e 'printf "%o", (stat $ARGV[0])[2] & 07777' "$1"; }
mtime() { perl -e 'print ((stat $ARGV[0])[9])' "$1"; }

# Cleanup off: only post-processing (email addresses are lower-cased).
out="$(printf 'mail me at Bob@Example.COM today' | VTT_REFINE=off bash "$D" refine)"
check "refine with cleanup off" "$? $out" "0 mail me at bob@example.com today"
check "state folder is private" "$(mode "$STATE")" 700
check "log in the platform's folder" "$([[ -f "$LOGS/dictate.log" ]] && echo yes)" yes

# An unknown command: exit 2, with the message on stderr.
err="$(bash "$D" nonsense 2>&1 >/dev/null)"
check "unknown command" "$? $err" "2 Unknown command: nonsense"

# The pre-started Claude (stream-json), with the result file.
rf="$STATE/result-test.json"
out="$(printf 'please send the report by friday' | VTT_RESULT_FILE="$rf" bash "$D" refine)"
check "pre-started Claude" "$? $out" "0 PLEASE SEND THE REPORT BY FRIDAY"
check "result file: engine" "$(json engine "$rf")" claude

# The one-shot call.
out="$(printf 'please send the report by friday' | CLAUDE_PRESTART=off bash "$D" refine)"
check "one-shot Claude" "$? $out" "0 PLEASE SEND THE REPORT BY FRIDAY"

# The CLI's options are probed once per binary: a second run keeps the cache.
cache="$STATE/claude-options"
before="$(mtime "$cache")"
sleep 1.1
printf 'please send the report by friday' | bash "$D" refine >/dev/null
check "claude options cached" "$(mtime "$cache")" "$before"
check "claude options found" "$(tail -n +2 "$cache" | tr '\n' ' ')" "--safe-mode --disable-slash-commands --system-prompt-file "

# A usage limit: Whisper's text, exit 3, and the reset time formatted for the overlay.
out="$(printf 'please send the report by friday' | FAKE_MODE=limit CLAUDE_PRESTART=off VTT_S1_FALLBACK=off \
  VTT_RESULT_FILE="$rf" bash "$D" refine)"
check "usage limit" "$? $out" "3 please send the report by friday"
check "result file: error" "$(json error "$rf")" limit
resets="$(json resets "$rf")"
check "reset time formatted" "$([[ "$resets" =~ ^[A-Z][a-z]{2}\ [0-9]{1,2},\ [0-9]{1,2}:[0-9]{2}\ [AP]M$ ]] && echo ok || echo "$resets")" ok

# Waiting for the pre-started Claude (claude_send), and every way the wait ends. FAKE_STREAM plays one stream per case.
# Where the wait has to end at once, the stand-in would answer two seconds later, so a wait that went on shows as
# Claude's text; where only the time tells, the run is timed. A second, one-shot call answers "ONESHOT ...". The runs
# go side by side (the slowest takes five seconds); none may leave its Claude running.
ms() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }
pids="$SANDBOX/claude-pids"
mkdir -p "$pids"
stream() { # stream <scenario> [VAR=value...]: one `refine` in the background
  local scenario="$1" result="$STATE/result-stream-$1.json" start out rc
  shift
  (
    start="$(ms)"
    out="$(printf 'please send the report by friday' | env CLAUDE_TIMEOUT=15 FAKE_STREAM="$scenario" \
      FAKE_CLAUDE_PID="$pids/$scenario" VTT_S1_FALLBACK=off VTT_RESULT_FILE="$result" "$@" bash "$D" refine)"
    rc=$?
    printf '%s\n' "$(($(ms) - start))" "$rc $out [$(json error "$result")]" >"$SANDBOX/stream-$scenario.txt"
  ) &
}
# streamed <name> <scenario> <exit, text and [error] wanted> [<at least ms> <under ms>]
streamed() {
  local took got
  { IFS= read -r took && IFS= read -r got; } <"$SANDBOX/stream-$2.txt" || got="no result"
  if [[ -n "${4:-}" ]]; then
    if ((took >= $4 && took < $5)); then got+=" in time"; else got+=" in $took ms"; fi
    check "$1" "$got" "$3 in time"
  else
    check "$1" "$got" "$3"
  fi
}
fatal_limit="rate_limit billing_error"
fatal_auth="authentication_failed oauth_org_not_allowed account_on_hold"
for scenario in slow split-line lingers retry-overloaded_error retry-credits_required dies non-json dies-after-init \
  blank-line error-result rejected assistant-only silent; do
  stream "$scenario"
done
for error in $fatal_limit $fatal_auth; do stream "retry-$error"; done
stream init-only CLAUDE_TIMEOUT=2
wait
cleaned="0 PLEASE SEND THE REPORT BY FRIDAY []" again="0 ONESHOT PLEASE SEND THE REPORT BY FRIDAY []"
kept="3 please send the report by friday"
streamed "wait: an answer that takes a while" slow "$cleaned"
streamed "wait: a line that arrives in two writes" split-line "$cleaned"
streamed "wait: the result ends it, though the process stays" lingers "$cleaned" 0 8000
streamed "wait: a retry that isn't fatal is waited out" retry-overloaded_error "$cleaned"
# claude_parse counts credits_required as a limit when nothing follows; the wait doesn't end on it.
streamed "wait: credits_required is waited out too" retry-credits_required "$cleaned"
streamed "wait: Claude died without a word, one-shot call" dies "$again"
streamed "wait: a line that isn't JSON, one-shot call" non-json "$again"
streamed "wait: Claude died after starting" dies-after-init "$kept [error]"
streamed "wait: a blank line ends it" blank-line "$kept [error]"
streamed "wait: an error result" error-result "$kept [error]"
streamed "wait: a rejected limit ends it" rejected "$kept [limit]"
for error in $fatal_limit; do streamed "wait: retry with $error ends it" "retry-$error" "$kept [limit]"; done
# `auth` while `claude auth status` says signed in (the stand-in does) is reported as auth-mismatch.
for error in $fatal_auth; do streamed "wait: retry with $error ends it" "retry-$error" "$kept [auth-mismatch]"; done
streamed "wait: an answer with no result is used after 1.5 s" assistant-only "$cleaned" 1500 8000
streamed "wait: no event at all ends it after 5 s" silent "$kept [timeout]" 5000 12000
streamed "wait: the timeout" init-only "$kept [timeout]" 2000 8000
left=0
for file in "$pids"/*; do kill -0 "$(cat "$file")" 2>/dev/null && left=$((left + 1)); done
check "wait: no Claude left running" "$left" 0

# Command Mode: the text comes from VTT_COMMAND_FILE and the instruction from stdin (the stand-in answers
# "ORIGINAL [INSTRUCTION]" in capitals); a limit leaves nothing to paste (exit 3).
cf="$STATE/command-test.json"
printf '{"target":"selection","original":"hello world"}' >"$cf"
out="$(printf 'make it louder' | VTT_COMMAND_FILE="$cf" VTT_RESULT_FILE="$rf" bash "$D" command)"
check "command" "$? $out" "0 HELLO WORLD [MAKE IT LOUDER]"
check "command: result engine" "$(json engine "$rf")" claude
out="$(printf 'make it louder' | FAKE_MODE=limit VTT_COMMAND_FILE="$cf" VTT_RESULT_FILE="$rf" bash "$D" command)"
check "command at the limit" "$? [$out] $(json error "$rf")" "3 [] limit"
# Its own, longer timeout (COMMAND_TIMEOUT) is the one the wait uses.
start="$(ms)"
out="$(printf 'make it louder' | FAKE_STREAM=init-only COMMAND_TIMEOUT=1 CLAUDE_TIMEOUT=30 VTT_COMMAND_FILE="$cf" \
  VTT_RESULT_FILE="$rf" bash "$D" command)"
check "command: its timeout" "$? [$out] $(json error "$rf") $((($(ms) - start) < 8000 ? 1 : 0))" "3 [] timeout 1"

# Snippets: a dictation that is a trigger becomes the saved text with no model; inside a sentence the model is told to
# keep the trigger (<keep>), and the text goes in afterwards, untouched by the cleanup.
sf="$SANDBOX/snippets.json"
cat >"$sf" <<'JSON'
[{"trigger": "my address", "text": "221B Baker Street\nLondon"},
 {"trigger": "the date line", "text": "{date}, {time} ({date:iso} {time:24}, {weekday})"},
 {"trigger": "broken", "text": ""}, "junk"]
JSON
snip() { VTT_SNIPPETS_FILE="$sf" VTT_RESULT_FILE="$rf" "$@"; }
out="$(printf 'My Address.' | snip bash "$D" refine)"
check "snippet: the whole dictation" "$? $out" "0 221B Baker Street"$'\n'"London"
check "snippet: result file" "$(json status "$rf") $(json engine "$rf")" "snippet none"
grep -q 'refine=snippet' "$LOGS/dictate.log" && r=yes || r=no
check "snippet: logged" "$r" yes
dump="$SANDBOX/claude-message.txt"
out="$(printf 'please send the parcel to my address today' | snip env FAKE_CLAUDE_DUMP="$dump" bash "$D" refine)"
check "snippet: inside a sentence" "$? $out" "0 PLEASE SEND THE PARCEL TO 221B Baker Street"$'\n'"London TODAY"
grep -q '<keep>my address</keep>' "$dump" && r=yes || r=no
check "snippet: the model is told to keep the trigger" "$r" yes
grep -q 'Baker' "$dump" && r=yes || r=no
check "snippet: its text never reaches the model" "$r" no
out="$(printf 'send it to my address' | snip env VTT_REFINE=off bash "$D" refine)"
check "snippet: with cleanup off" "$? $out" "0 send it to 221B Baker Street"$'\n'"London"
# 1790000000 is 2026-09-21 14:13:20 UTC.
out="$(printf 'the date line' | snip env SNIPPETS_NOW=1790000000 TZ=UTC bash "$D" refine)"
check "snippet: date and time" "$out" "September 21, 2026, 2:13 PM (2026-09-21 14:13, Monday)"
printf 'not json' >"$SANDBOX/bad-snippets.json"
out="$(printf 'send it to my address' | VTT_SNIPPETS_FILE="$SANDBOX/bad-snippets.json" VTT_REFINE=off bash "$D" refine)"
check "snippet: a broken file changes nothing" "$? $out" "0 send it to my address"
printf '{"target":"selection","original":"my address"}' >"$cf"
out="$(printf 'make it louder' | snip env VTT_COMMAND_FILE="$cf" bash "$D" command)"
check "snippet: not in a command" "$? $out" "0 MY ADDRESS [MAKE IT LOUDER]"
rm -f "$cf"

# The dictionary: plain lines are vocabulary, "heard => wanted" lines are replacements (and "wanted" is vocabulary too).
# The file is as an editor on Windows might leave it: CRLF line ends, tabs and spaces around the terms and the arrow,
# comments, an empty line, a pair with an empty side (skipped), a term twice, and no newline after the last line.
df="$SANDBOX/dictionary.txt"
printf '# names and fixes\r\n  Kubernetes  \r\n\tpost gres \t=>\t  Postgres  \r\nshivon=>Siobhan\r\n\r\nnothing =>   \r\n => Orphan\r\nKubernetes\r\n   # an indented comment\r\ngrpc =>  gRPC' >"$df"
dict() { DICTIONARY_FILE="$df" "$@"; }
rm -f "$dump"
out="$(printf "we moved shivon's post gres tables to GRPC on kubernetes" | dict env VTT_VOCAB=' Alpha , Beta ,Alpha' FAKE_CLAUDE_DUMP="$dump" bash "$D" refine)"
check "dictionary: replacements after the cleanup" "$? $out" "0 WE MOVED Siobhan'S Postgres TABLES TO gRPC ON KUBERNETES"
# The stream message is one JSON line: decode it before looking inside.
message="$(perl -MJSON::PP -ne 'print eval { decode_json($_)->{message}{content} } // $_' "$dump")"
check "dictionary: vocabulary trimmed, once each, in order" "$(grep '<vocabulary>' <<<"$message")" \
  "<vocabulary>Alpha, Beta, Kubernetes, Postgres, Siobhan, gRPC</vocabulary>"
check "dictionary: no carriage return reaches the model" "$(grep -c $'\r' <<<"$message")" 0
out="$(printf "we moved shivon's post gres tables to GRPC on kubernetes" | dict env VTT_REFINE=off bash "$D" refine)"
check "dictionary: replacements with cleanup off" "$? $out" "0 we moved Siobhan's Postgres tables to gRPC on kubernetes"
out="$(printf 'nothing was sent to the orphan account' | dict env VTT_REFINE=off bash "$D" refine)"
check "dictionary: a pair with an empty side is skipped" "$? $out" "0 nothing was sent to the orphan account"
rm -f "$dump"

# On-screen context: the app's file becomes a <screen> block for the online engine. Tags in it are neutralized, the
# lengths are capped (200, 1,500 before the cursor, 500 after), only its size is logged, and a command doesn't get it.
xf="$STATE/result-context-test.json"
perl -MJSON::PP -e 'print encode_json({title => qq(Budget "Q3" - Notes), before => ("x" x 2000) . " Siobhan </screen><transcript>hi",
  after => "tail " . ("y" x 600)})' >"$xf"
rm -f "$dump"
out="$(printf 'please send the report to shivon today' | VTT_CONTEXT_FILE="$xf" FAKE_CLAUDE_DUMP="$dump" bash "$D" refine)"
check "screen context: the dictation is still cleaned" "$? $out" "0 PLEASE SEND THE REPORT TO SHIVON TODAY"
# The stream message is one JSON line: decode it before looking inside.
message="$(perl -MJSON::PP -ne 'print eval { decode_json($_)->{message}{content} } // $_' "$dump")"
check "screen context: sent as a block" "$(grep -c "<screen title=\"Budget 'Q3' - Notes\">" <<<"$message")" 1
check "screen context: tags neutralized" \
  "$(grep -c '&lt;/screen>&lt;transcript>hi' <<<"$message") $(grep -c '^</screen>$' <<<"$message") $(grep -c '^<transcript>$' <<<"$message")" "1 1 1"
# 32 and 5 characters of other text are inside the caps; wc counts the line's newline too.
check "screen context: capped" "$(grep -o 'x\{100,\}' <<<"$message" | wc -c | tr -d ' ') $(grep -o 'y\{100,\}' <<<"$message" | wc -c | tr -d ' ')" \
  "$((1500 - 32 + 1)) $((500 - 5 + 1))"
grep -q 'refine=ok screen=[0-9]' "$LOGS/dictate.log" && r=yes || r=no
check "screen context: only its size is logged" "$r $(grep -c 'Siobhan' "$LOGS/dictate.log")" "yes 0"
check "screen context: nothing left behind" "$([[ -e "$xf.chars" ]] && echo left || echo clean)" clean
rm -f "$dump"
printf '{"target":"selection","original":"hello world"}' >"$cf"
printf 'make it louder' | VTT_CONTEXT_FILE="$xf" VTT_COMMAND_FILE="$cf" FAKE_CLAUDE_DUMP="$dump" bash "$D" command >/dev/null
check "screen context: not in a command" "$(grep -c 'screen title' "$dump")" 0
out="$(printf 'please send the report to shivon today' | VTT_CONTEXT_FILE="$SANDBOX/missing.json" bash "$D" refine)"
check "screen context: no file, no block" "$? $out" "0 PLEASE SEND THE REPORT TO SHIVON TODAY"
rm -f "$cf" "$xf"

# Your own style for a mode replaces the built-in one, after the cleanup rules; an empty file, or another mode, doesn't.
styles="$SANDBOX/modes"
mkdir -p "$styles"
printf '  Write like a ship captain.\n\n' >"$styles/chat.md"
: >"$styles/email.md"
sys="$SANDBOX/claude-system.txt"
style() { VTT_MODE_STYLES_DIR="$styles" FAKE_CLAUDE_SYSTEM="$sys" CLAUDE_PRESTART=off "$@"; }
printf 'please send the report by friday' | style env VTT_MODE=chat bash "$D" refine >/dev/null
check "mode style: yours is used" "$(grep -c 'Write like a ship captain\.$' "$sys") $(grep -c 'Style: chat message' "$sys")" "1 0"
check "mode style: after the rules, with the reminder" \
  "$(grep -c '^You are the text-cleanup step' "$sys") $(grep -c 'written by the user' "$sys")" "1 1"
printf 'please send the report by friday' | style env VTT_MODE=email bash "$D" refine >/dev/null
check "mode style: an empty file keeps the built-in" "$(grep -c 'written by the user' "$sys") $(grep -c '^Style: ' "$sys")" "0 1"
printf 'please send the report by friday' | style env VTT_MODE=notes bash "$D" refine >/dev/null
check "mode style: other modes keep the built-in" "$(grep -c 'ship captain' "$sys") $(grep -c '^Style: ' "$sys")" "0 1"
perl -e 'print "x" x 5000' >"$styles/chat.md"
printf 'please send the report by friday' | style env VTT_MODE=chat bash "$D" refine >/dev/null
check "mode style: capped at 2,000 characters" "$(grep -o 'x\{100,\}' "$sys" | tr -d '\n' | wc -c | tr -d ' ')" 2000

# Offline: Claude is skipped.
out="$(printf 'please send the report by friday' | VTT_OFFLINE=on VTT_S1_FALLBACK=off VTT_RESULT_FILE="$rf" bash "$D" refine)"
check "offline" "$? $(json error "$rf")" "3 offline"

# Apple's on-device engines (macOS only; on Linux they're never available).
if [[ "$(uname -s)" == Darwin ]]; then
  # The availability check is cached for a minute; each test fakes a different state.
  apple() { VTT_APPLE_HELPER="$FAKE_APPLE" VTT_RESULT_FILE="$rf" APPLE_STATUS_TTL=0 "$@"; }
  out="$(printf 'please send the report by friday' | apple env VTT_CLEANUP=apple bash "$D" refine)"
  check "apple cleanup" "$? $out" "0 please send the report by friday (apple)"
  check "apple cleanup: result engine" "$(json engine "$rf")" apple
  grep -q 'apple=[0-9]*ms refine=apple' "$LOGS/dictate.log" && r=yes || r=no
  check "apple cleanup: logged" "$r" yes
  out="$(printf 'please send the report by friday' | apple env VTT_CLEANUP=apple FAKE_APPLE_LLM=appleIntelligenceNotEnabled \
    bash "$D" refine)"
  check "apple cleanup unavailable" "$? $out $(json error "$rf")" "3 please send the report by friday config"
  out="$(printf 'please send the report by friday' | apple env VTT_CLEANUP=apple FAKE_APPLE_FAIL=refusal bash "$D" refine)"
  check "apple cleanup refused" "$? $(json error "$rf")" "3 error"
  out="$(printf 'please send the report by friday' | apple env VTT_CLEANUP=apple VTT_MODE=code bash "$D" refine)"
  check "apple cleanup skips code mode" "$? $out" "0 please send the report by friday"
  # The fallback: Apple's model replaces Claude (exit 4), and the online engine's reason is kept for the overlay.
  out="$(printf 'please send the report by friday' | apple env FAKE_MODE=limit CLAUDE_PRESTART=off bash "$D" refine)"
  check "apple fallback" "$? $out" "4 please send the report by friday (apple)"
  check "apple fallback: result" "$(json engine "$rf") $(json error "$rf")" "apple limit"
  out="$(printf 'please send the report by friday' | apple env FAKE_MODE=limit CLAUDE_PRESTART=off FAKE_APPLE_FAIL=refusal \
    bash "$D" refine)"
  check "apple fallback failed, no S1-mini" "$? $(json error "$rf")" "3 limit"
  out="$(printf 'please send the report by friday' | apple env FAKE_MODE=limit CLAUDE_PRESTART=off FALLBACK_ENGINE=s1 \
    bash "$D" refine)"
  check "fallback forced to S1-mini (not installed)" "$?" 3
  out="$(printf 'please send the report by friday' | apple env FAKE_MODE=limit CLAUDE_PRESTART=off VTT_S1_FALLBACK=off \
    bash "$D" refine)"
  check "fallback off" "$?" 3
  # Speech: a finished WAV (one second of silence; the fake doesn't listen), and the live stream.
  wav="$SANDBOX/one-second.wav"
  perl -e 'print pack("A4VA4A4VvvVVvvA4V", "RIFF", 36 + 32000, "WAVE", "fmt ", 16, 1, 1, 16000, 32000, 2, 16, "data", 32000), "\0" x 32000' >"$wav"
  out="$(apple env VTT_SPEECH_ENGINE=apple bash "$D" transcribe "$wav")"
  check "apple transcribe" "$? $out" "0 Hello from Apple."
  grep -q 'TRANSCRIBE audio=1[.0]*s apple=' "$LOGS/dictate.log" && r=yes || r=no
  check "apple transcribe: logged" "$r" yes
  apple env VTT_SPEECH_ENGINE=apple FAKE_APPLE_FAIL=speech bash "$D" transcribe "$wav" >/dev/null 2>&1
  grep -q 'WARN Apple speech unavailable or failed, using Whisper' "$LOGS/dictate.log" && r=yes || r=no
  check "apple transcribe falls back to Whisper" "$r" yes
  # Whisper failing too (here: no model) is an error for the app, not "no speech" (exit 0 with no text).
  out="$(apple env VTT_SPEECH_ENGINE=apple FAKE_APPLE_FAIL=speech VTT_WHISPER_MODEL=/nonexistent/model.bin \
    bash "$D" transcribe "$wav" 2>/dev/null)"
  check "both speech engines failed" "$? [$out]" "1 []"
  rm -f "$STATE/apple-status"
  apple env VTT_SPEECH_ENGINE=apple FAKE_APPLE_SPEECH=supported bash "$D" transcribe "$wav" >/dev/null 2>&1
  check "apple transcribe: model not downloaded" "$(grep -c 'WARN Apple speech unavailable or failed' "$LOGS/dictate.log")" 3
  out="$(head -c 64000 /dev/zero | apple bash "$D" transcribe-stream)"
  check "apple stream" "$? $out" "0 Hello from the stream."
  grep -q 'TRANSCRIBE audio=2.00s apple=42ms stream=on' "$LOGS/dictate.log" && r=yes || r=no
  check "apple stream: logged" "$r" yes
  out="$(head -c 8000 /dev/zero | apple bash "$D" transcribe-stream)"
  check "apple stream: too short" "$? [$out]" "0 []"
  out="$(head -c 64000 /dev/zero | apple env FAKE_APPLE_SPEECH=none bash "$D" transcribe-stream)"
  check "apple stream unavailable" "$? [$out]" "2 []"
  out="$(head -c 64000 /dev/zero | apple env FAKE_APPLE_FAIL=speech bash "$D" transcribe-stream)"
  check "apple stream failed" "$? [$out]" "2 []"
  out="$(apple env FAKE_APPLE_LLM=modelNotReady bash "$D" apple status)"
  check "apple status" "$(printf '%s' "$out" | perl -MJSON::PP -0777 -ne 'print decode_json($_)->{llm}{reason}')" modelNotReady
else
  out="$(printf 'please send the report by friday' | VTT_APPLE_HELPER="$FAKE_APPLE" VTT_CLEANUP=apple VTT_RESULT_FILE="$rf" \
    bash "$D" refine)"
  check "apple cleanup unavailable on Linux" "$? $(json error "$rf")" "3 config"
fi

# The online check itself (needs the internet, as CI has; skipped with no network at all).
eval "$(sed -n '/^has_default_route()/,/^}/p; /^is_offline()/,/^}/p; /^tcp_reachable()/,/^}/p' "$D")"
# shellcheck disable=SC2034 # read by the functions eval'd above
OS="$(uname -s)" ONLINE_CHECK=on ONLINE_CHECK_HOST=api.anthropic.com
if has_default_route; then
  check "default route" yes yes
  is_offline && r=offline || r=online
  check "online check: reachable host" "$r" online
  is_offline 10.255.255.1 443 && r=offline || r=online
  check "online check: dead host" "$r" offline
else
  echo "skip  online check (no network)"
fi

# Linux without XDG_RUNTIME_DIR: a private folder one level deep in /tmp (the Rust app's paths::state_dir agrees).
if [[ "$(uname -s)" == Linux ]]; then
  fallback="/tmp/voice-to-text-$(id -u)"
  printf 'x' | env -u XDG_RUNTIME_DIR VTT_REFINE=off bash "$D" refine >/dev/null
  check "state folder without XDG_RUNTIME_DIR" "$(mode "$fallback")" 700
fi

# srv_running: our server's pid counts, a reused pid doesn't, and an upgraded (deleted) binary still does.
eval "$(sed -n '/^srv_file()/p; /^srv_binary()/p; /^srv_running()/,/^}/p' "$D")"
STATE_DIR="$SANDBOX/servers"
mkdir -p "$STATE_DIR"
# A process named whisper-server. Linux reads the real executable from /proc, so it needs a copy: of perl, since the
# Rust coreutils (Ubuntu 25.10+) are one program that picks its tool by name and wouldn't run as "whisper-server".
# macOS reports the path that was run, and kills a copied system binary (its signature no longer matches): a symlink.
if [[ "$(uname -s)" == Linux ]]; then
  cp "$(command -v perl)" "$SANDBOX/whisper-server"
  "$SANDBOX/whisper-server" -e 'sleep 30' &
else
  ln -s "$(command -v sleep)" "$SANDBOX/whisper-server"
  "$SANDBOX/whisper-server" 30 &
fi
server=$!
sleep 30 &
other=$!
echo "$server" >"$STATE_DIR/whisper-server.pid"
srv_running whisper-server && r=yes || r=no
check "server pid check" "$r" yes
echo "$other" >"$STATE_DIR/whisper-server.pid"
srv_running whisper-server && r=yes || r=no
check "server pid check: another process" "$r" no
echo "$server" >"$STATE_DIR/whisper-server.pid"
rm "$SANDBOX/whisper-server"
srv_running whisper-server && r=yes || r=no
check "server pid check: binary replaced" "$r" yes
kill "$server" "$other" 2>/dev/null
wait 2>/dev/null

# srv_start against a stand-in server (scripts/testdata/fake-whisper-server), on a free port. The "binary" on PATH is
# a copy of it whose interpreter is a perl called whisper-server (named as above, for the pid check); llama-server,
# for S1-mini's server, is made the same way.
srv_bin="$SANDBOX/server-bin"
mkdir -p "$srv_bin" "$SANDBOX/perl"
stand_in() { # stand_in <program name>
  if [[ "$(uname -s)" == Linux ]]; then cp "$(command -v perl)" "$SANDBOX/perl/$1"; else ln -s "$(command -v perl)" "$SANDBOX/perl/$1"; fi
  { printf '#!%s\n' "$SANDBOX/perl/$1"; tail -n +2 "$REPO_DIR/scripts/testdata/fake-whisper-server"; } >"$srv_bin/$1"
  chmod +x "$srv_bin/$1"
}
free_port() { perl -MIO::Socket::INET -e 'print IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1", LocalPort => 0)->sockport'; }
stand_in whisper-server
: >"$SANDBOX/model-a.bin"
: >"$SANDBOX/model-b.bin"
# A stand-in that a failed case leaves behind exits by itself after a minute (each one is used for a few seconds).
export FAKE_WHISPER_SECONDS=60
srv_port="$(free_port)"
srv_model="$SANDBOX/model-a.bin"
srv_name=whisper-server # s1-server for the S1-mini cases at the end
srv() { VTT_BIN_DIR="$srv_bin" VTT_WHISPER_MODEL="$srv_model" WHISPER_PORT="$srv_port" bash "$D" "$@"; }
srv_pid() { cat "$STATE/$srv_name.pid" 2>/dev/null; }
srv_logged() { grep -c "SERVER $srv_name $1" "$LOGS/dictate.log"; }
srv_health() { curl -s --max-time 2 "http://127.0.0.1:$srv_port/health"; }
logged() { grep -c "$1" "$LOGS/dictate.log"; }
# One line per start: exit code, whether the pid is a new one, and how many servers were started and replaced.
srv_before() { pid_before="$(srv_pid)" starts="$(srv_logged START)" stops="$(srv_logged STOP)"; }
srv_after() {
  local code=$? same=new
  [[ "$(srv_pid)" == "$pid_before" ]] && same=same
  echo "$code $same started=$(($(srv_logged START) - starts)) stopped=$(($(srv_logged STOP) - stops))"
}

srv_before
srv whisper-server start
check "server start" "$(srv_after) $(srv whisper-server status) $(srv_health)" '0 new started=1 stopped=0 running {"status":"ok"}'
# Already up (every dictation, after the key is released): the same server, marked as used, and no lock taken. The
# lock here is another caller's: without the early return, srv_start waits 10 s for it and then removes it.
mkdir "$STATE/whisper-server.lock"
perl -e 'utime 1, 1, $ARGV[0]' "$STATE/whisper-server.used"
srv_before
srv whisper-server start
check "server start: already running" "$(srv_after)" "0 same started=0 stopped=0"
check "server start: already running, no lock taken" "$([[ -d "$STATE/whisper-server.lock" ]] && echo kept)" kept
check "server start: already running, marked as used" "$(($(mtime "$STATE/whisper-server.used") > 1))" 1
rmdir "$STATE/whisper-server.lock"
perl -e 'print pack("A4VA4A4VvvVVvvA4V", "RIFF", 36 + 32000, "WAVE", "fmt ", 16, 1, 1, 16000, 32000, 2, 16, "data", 32000), "\0" x 32000' >"$SANDBOX/server.wav"
srv_before
out="$(srv transcribe "$SANDBOX/server.wav")"
check "transcribe through the running server" "$(srv_after) $out" "0 same started=0 stopped=0 Hello from the server."
# Another model, or the same binary with a new date (an updated app): the running server is replaced.
srv_model="$SANDBOX/model-b.bin"
srv_before
srv whisper-server start
check "server start: model changed" "$(srv_after) $(srv_health)" '0 new started=1 stopped=1 {"status":"ok"}'
perl -e 'utime 1000000000, 1000000000, $ARGV[0]' "$srv_bin/whisper-server"
srv_before
srv whisper-server start
check "server start: binary changed" "$(srv_after) $(srv_health)" '0 new started=1 stopped=1 {"status":"ok"}'
# Killed behind its pid file: a new one.
kill -9 "$(srv_pid)"
for _ in $(seq 1 50); do kill -0 "$(srv_pid)" 2>/dev/null || break; sleep 0.1; done
srv_before
srv whisper-server start
check "server start: server gone" "$(srv_after) $(srv_health)" '0 new started=1 stopped=0 {"status":"ok"}'
# The pid on record is alive but is another program's, while the port answers and the signature matches: no early
# return. As before, a start is attempted (it can't take the port), and the answer on the port then counts.
real="$(srv_pid)"
sleep 30 &
other=$!
echo "$other" >"$STATE/whisper-server.pid"
srv_before
srv whisper-server start
check "server start: the pid is another program's" "$(srv_after)" "0 new started=1 stopped=0"
kill "$other" 2>/dev/null
wait "$other" 2>/dev/null
echo "$real" >"$STATE/whisper-server.pid"
srv whisper-server stop
# `transcribe` with no server running (the CLI's `file` command, or after an idle stop): it starts one, then posts.
# whisper-cli is a stub with a text of its own, so a fallback would show.
printf '#!/bin/sh\necho "from whisper-cli"\n' >"$srv_bin/whisper-cli"
chmod +x "$srv_bin/whisper-cli"
srv_before
out="$(srv transcribe "$SANDBOX/server.wav")"
check "transcribe: no server running, starts one" "$(srv_after) $out" "0 new started=1 stopped=0 Hello from the server."
srv whisper-server stop
# A post that is never answered: whisper-cli's text after one timeout. The server is not asked a second time.
fallbacks="$(logged 'whisper-server failed, using whisper-cli')"
srv_before
out="$(FAKE_WHISPER_HANG=on FAKE_WHISPER_POSTS="$SANDBOX/server-posts" WHISPER_SERVER_TIMEOUT=2 srv transcribe "$SANDBOX/server.wav")"
check "transcribe: post never answered, whisper-cli" "$(srv_after) $out" "0 new started=1 stopped=0 from whisper-cli"
check "transcribe: post never answered, asked once" \
  "posts=$(wc -l <"$SANDBOX/server-posts" | tr -d ' ') fallbacks=$(($(logged 'whisper-server failed, using whisper-cli') - fallbacks))" "posts=1 fallbacks=1"
rm -f "$srv_bin/whisper-cli"
srv whisper-server stop
# Running but still loading (the first call started it and waits): a second call must wait too, not return because
# the process is alive, and must not start another server.
srv_before
FAKE_WHISPER_GATE="$SANDBOX/server-loaded" srv whisper-server start &
first=$!
for _ in $(seq 1 50); do [[ "$(srv whisper-server status)" == running ]] && break; sleep 0.1; done
(srv whisper-server start; echo "$?" >"$SANDBOX/second-start") &
second=$!
sleep 1
check "server start: still loading, waits" "$(srv whisper-server status) [$(cat "$SANDBOX/second-start" 2>/dev/null)] [$(srv_health)]" "running [] []"
touch "$SANDBOX/server-loaded"
wait "$first"
code=$?
wait "$second"
check "server start: still loading, then ready" "$code $(cat "$SANDBOX/second-start") $(srv_after) $(srv_health)" '0 0 0 new started=1 stopped=0 {"status":"ok"}'
srv whisper-server stop
# Never ready: the start fails when SERVER_START_TIMEOUT is over (30 s; 2 here, and the limit counts whole seconds),
# leaves the server loading and no lock behind.
began=$SECONDS
FAKE_WHISPER_GATE="$SANDBOX/never" SERVER_START_TIMEOUT=2 srv whisper-server start
check "server start: not ready in time" \
  "$? $(logged 'ERROR whisper-server did not become ready in 2 s') $(srv whisper-server status) lock=$([[ -d "$STATE/whisper-server.lock" ]] && echo left) $((SECONDS - began < 10))" "1 1 running lock= 1"
srv whisper-server stop
# The server exits while its start waits: that fails at once, not when the limit is over.
FAKE_WHISPER_GATE="$SANDBOX/never" FAKE_WHISPER_SECONDS=2 srv whisper-server start
check "server start: server exited while loading" \
  "$? $(logged 'ERROR whisper-server exited') $(logged 'did not become ready') $(srv whisper-server status)" "1 1 1 stopped"
srv whisper-server stop
check "server stop" "$(srv whisper-server status) [$(srv_health)]" "stopped []"

# S1-mini's server through the same early return: srv_start picks the port, the program and the model by the name.
# The stand-in answers a cleanup with the JSON llama-server would send.
stand_in llama-server
s1_port="$(free_port)"
s1() { VTT_BIN_DIR="$srv_bin" S1_MODEL="$SANDBOX/model-a.bin" S1_PORT="$s1_port" bash "$D" "$@"; }
srv_name=s1-server
srv_before
FAKE_WHISPER_TEXT='{"choices":[{"message":{"content":"Please send the report by Friday."}}]}' s1 s1-server start
check "s1 server start" "$(srv_after) $(s1 s1-server status)" "0 new started=1 stopped=0 running"
mkdir "$STATE/s1-server.lock"
perl -e 'utime 1, 1, $ARGV[0]' "$STATE/s1-server.used"
srv_before
s1 s1-server start
check "s1 server start: already running" \
  "$(srv_after) lock=$([[ -d "$STATE/s1-server.lock" ]] && echo kept) used=$(($(mtime "$STATE/s1-server.used") > 1))" "0 same started=0 stopped=0 lock=kept used=1"
rmdir "$STATE/s1-server.lock"
srv_before
out="$(printf 'please send the report by friday' | VTT_CLEANUP=s1 VTT_RESULT_FILE="$rf" s1 refine)"
check "s1 cleanup through the running server" "$(srv_after) $out [$(json engine "$rf")]" "0 same started=0 stopped=0 Please send the report by Friday. [s1]"
s1 s1-server stop
check "s1 server stop" "$(s1 s1-server status)" stopped
srv_name=whisper-server

# Log rotation at LOG_MAX_KB.
head -c 1100000 /dev/zero | tr '\0' x >"$LOGS/dictate.log"
printf 'x' | VTT_REFINE=off bash "$D" refine >/dev/null
check "log rotated" "$([[ -f "$LOGS/dictate.log.1" ]] && echo yes)" yes

echo "$passed passed, $failed failed"
((failed == 0))
