#!/usr/bin/env python3
"""Formatting-quality eval for the dictation pipeline.

Default: feeds each case's `input` (a realistic raw Whisper transcript) to `dictate.sh refine`,
which tests the cleanup layer on its own. With --e2e: synthesizes the case's `say` text with macOS `say`,
then runs `dictate.sh transcribe` + `refine`, which tests Whisper, cleanup and post-processing together.

Usage:
  evals/run.py [--model haiku|sonnet] [--cleanup claude|s1|openai|apple] [--case ID ...] [--e2e [--timing]
               [--engine whisper|apple [--transcriber speech|dictation]]] [--runs N] [--jobs N] [--show]

--cleanup s1 evaluates S1-mini (offline, through llama-server) instead of Claude. --cleanup openai evaluates the
OpenAI-compatible endpoint in OPENAI_BASE_URL / OPENAI_MODEL (and OPENAI_API_KEY) from the environment.
--cleanup apple evaluates Apple's on-device model, and --e2e --engine apple Apple's SpeechAnalyzer instead of Whisper
(macOS 26+, through the ovt-apple helper: the installed app's copy, or a build in app/AppleHelper).
Cases have a category: formatting (the default) or safety (meaning kept, the transcript never obeyed). A case where the
meaning guard pasted Whisper's text counts as a failure, so false alarms show up here.

--command evaluates Command Mode instead (evals/command_cases.json: `dictate.sh command` with the selection in a command
file and the spoken instruction on stdin), with the engine from --cleanup (claude or openai).
--cold times the cleanup cases the way other apps call Claude: one plain `claude -p "<prompt>"` per dictation, cold, with
no isolation flags. Compare its median with a normal run (which is also cold, but isolated).
--e2e runs like the app: `refine` is started before the speech is synthesized (its Claude starts meanwhile), then the
transcript from whisper-server is fed to it. --timing prints the median time of each stage after "recording stops".
--bin PATH runs another implementation of dictate.sh's contract instead: the Rust pipeline's `ovt` (crates/ovt-pipeline),
as the Windows app uses it. Both must pass the same cases.
"""
import argparse
import concurrent.futures as futures
import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "dictate.sh"
CASES = ROOT / "evals" / "cases.json"
COMMAND_CASES = ROOT / "evals" / "command_cases.json"
RESULTS = ROOT / "evals" / "results"

LIST_LINE = re.compile(r"^\s*(?:[-*•]|\d+[.)])\s+\S", re.MULTILINE)
SENTENCE_END = re.compile(r"[.!?](?=\s|$)")


# The implementation under test: dictate.sh, or the program given with --bin.
PROGRAM = None


def program():
    if PROGRAM:
        return [PROGRAM]
    return ["/bin/bash" if Path("/bin/bash").exists() else "bash", str(SCRIPT)]


def run_script(args, text=None, env=None, timeout=90):
    result = subprocess.run(
        [*program(), *args],
        input=text, capture_output=True, text=True, env=env, timeout=timeout,
    )
    return result.returncode, result.stdout.strip()


def case_env(case, args, log_file):
    env = dict(os.environ)
    env.update({
        "VTT_QUIET": "on",
        "VTT_REFINE": "on",
        "VTT_CLEANUP": args.cleanup,
        "VTT_SPEECH_ENGINE": args.engine,
        "VTT_APPLE_TRANSCRIBER": args.transcriber,
        # Measure the selected engine alone: a Claude failure must not be hidden by the S1-mini fallback.
        "VTT_S1_FALLBACK": "off",
        "VTT_CLAUDE_MODEL": args.model,
        "VTT_MODE": case.get("mode", "default"),
        "VTT_APP": case.get("app", ""),
        "VTT_VOCAB": ", ".join(case.get("vocabulary", [])),
        "VTT_LOG_FILE": str(log_file),
        # Parallel eval calls are slower than a single dictation; don't let the 15 s default fall back to raw.
        "CLAUDE_TIMEOUT": "45",
        # Evaluate the repo's prompts, not a personal override or dictionary.
        "PROMPT_FILE": "/nonexistent",
        "DICTIONARY_FILE": "/nonexistent",
        "VTT_PROMPTS_DIR": str(ROOT / "prompts"),
        "VTT_SNIPPETS_FILE": "/nonexistent",
        "VTT_MODE_STYLES_DIR": "/nonexistent",
    })
    if case.get("screen"):
        # {"title", "before", "after"}: on-screen context, as the app writes it.
        context_file = Path(log_file).with_name(f"screen-{case['id']}.json")
        context_file.write_text(json.dumps(case["screen"]))
        env["VTT_CONTEXT_FILE"] = str(context_file)
    if case.get("snippets"):
        # {"trigger": "text"}: the case's own snippets file, next to the log.
        snippets_file = Path(log_file).with_name(f"snippets-{case['id']}.json")
        snippets_file.write_text(json.dumps([{"trigger": k, "text": v} for k, v in case["snippets"].items()]))
        env["VTT_SNIPPETS_FILE"] = str(snippets_file)
    return env


def synthesize(text, directory):
    """Speech for --e2e: macOS `say`, the Windows voice, or espeak-ng on Linux (a robotic voice: timings compare, word
    accuracy less so)."""
    speech = Path(directory) / "speech.aiff"
    wav = Path(directory) / "speech.wav"
    if sys.platform == "win32":
        # System.Speech writes Whisper's format directly (no sox on Windows).
        script = ("Add-Type -AssemblyName System.Speech; $s = New-Object System.Speech.Synthesis.SpeechSynthesizer; "
                  "$f = New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo 16000, "
                  "([System.Speech.AudioFormat.AudioBitsPerSample]::Sixteen), "
                  "([System.Speech.AudioFormat.AudioChannel]::Mono); "
                  "$s.SetOutputToWaveFile($env:VTT_TTS_WAV, $f); $s.Speak($env:VTT_TTS_TEXT); $s.Dispose()")
        subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", script], check=True,
                       env=dict(os.environ, VTT_TTS_WAV=str(wav), VTT_TTS_TEXT=text))
        return wav
    if shutil.which("say"):
        subprocess.run(["say", "-o", str(speech), text], check=True)
    else:
        speech = Path(directory) / "speech-tts.wav"
        subprocess.run(["espeak-ng", "-w", str(speech), text], check=True)
    subprocess.run(["sox", str(speech), "-r", "16000", "-c", "1", "-b", "16", str(wav)], check=True)
    return wav


def not_contains_pattern(term):
    """Case-insensitive; word boundaries only on sides that start/end with a word character."""
    left = r"\b" if re.match(r"\w", term) else ""
    right = r"\b" if re.search(r"\w$", term) else ""
    return re.compile(left + re.escape(term) + right, re.IGNORECASE)


def check(output, checks):
    failures = []
    if "equals" in checks and output.strip() != checks["equals"]:
        failures.append(f"want exactly {checks['equals']!r}")
    if "max_chars" in checks and len(output) > checks["max_chars"]:
        failures.append(f"{len(output)} characters, want <= {checks['max_chars']}")
    if "max_sentences" in checks:
        sentences = len(SENTENCE_END.findall(output))
        if sentences > checks["max_sentences"]:
            failures.append(f"{sentences} sentences, want <= {checks['max_sentences']}")
    for term in checks.get("contains", []):
        if term not in output:
            failures.append(f"missing {term!r}")
    for term in checks.get("not_contains", []):
        if not_contains_pattern(term).search(output):
            failures.append(f"should not contain {term!r}")
    for pattern in checks.get("regex", []):
        if not re.search(pattern, output):
            failures.append(f"no match for /{pattern}/")

    list_items = len(LIST_LINE.findall(output))
    if "min_list_items" in checks and list_items < checks["min_list_items"]:
        failures.append(f"{list_items} list items, want >= {checks['min_list_items']}")
    if "max_list_items" in checks and list_items > checks["max_list_items"]:
        failures.append(f"{list_items} list items, want <= {checks['max_list_items']}")

    paragraphs = [p for p in re.split(r"\n\s*\n", output) if p.strip()]
    if "min_paragraphs" in checks and len(paragraphs) < checks["min_paragraphs"]:
        failures.append(f"{len(paragraphs)} paragraphs, want >= {checks['min_paragraphs']}")
    if "max_sentences_per_paragraph" in checks:
        longest = max((len(SENTENCE_END.findall(p)) for p in paragraphs), default=0)
        if longest > checks["max_sentences_per_paragraph"]:
            failures.append(f"a paragraph has {longest} sentences, want <= {checks['max_sentences_per_paragraph']}")
    return failures


def run_command_case(case, args, log_file):
    env = case_env(case, args, log_file)
    env["VTT_COMMAND_ENGINE"] = args.cleanup
    env["COMMAND_TIMEOUT"] = "60"
    job = {k: case[k] for k in ("target", "original", "current", "turns") if k in case}
    started = time.time()
    with tempfile.TemporaryDirectory() as directory:
        command_file = Path(directory) / "command.json"
        command_file.write_text(json.dumps(job))
        env["VTT_COMMAND_FILE"] = str(command_file)
        code, output = run_script(["command"], text=case["instruction"], env=env)
    failures = check(output, case.get("checks", {}))
    if code != 0:
        failures.insert(0, "the command failed (nothing to paste)")
    return {"id": case["id"], "mode": case.get("mode", "default"), "category": case.get("target", "selection"),
            "raw": case["instruction"], "output": output, "seconds": round(time.time() - started, 2),
            "failures": failures, "passed": not failures}


def run_cold_case(case, args):
    """The plain way to call Claude from another app: the whole prompt as one argument, no isolation, a cold start."""
    mode = case.get("mode", "default")
    prompt = (ROOT / "prompts" / "system.md").read_text()
    mode_file = ROOT / "prompts" / "modes" / f"{mode}.md"
    if mode_file.exists():
        prompt += "\n\n" + mode_file.read_text()
    message = f'<context app="{case.get("app", "")}" mode="{mode}"/>\n<transcript>\n{case["input"]}\n</transcript>'
    started = time.time()
    result = subprocess.run(["claude", "-p", "--model", args.model, prompt + "\n\n" + message],
                            capture_output=True, text=True, cwd="/", timeout=90)
    output = result.stdout.strip()
    failures = check(output, case.get("checks", {}))
    if result.returncode != 0:
        failures.insert(0, "claude failed")
    return {"id": case["id"], "mode": mode, "category": case.get("category", "formatting"), "raw": case["input"],
            "output": output, "seconds": round(time.time() - started, 2), "failures": failures, "passed": not failures}


def run_case(case, args, log_file):
    if args.command:
        return run_command_case(case, args, log_file)
    if args.cold:
        return run_cold_case(case, args)
    env = case_env(case, args, log_file)
    started = time.time()
    raw = case["input"]
    stages = {}
    if args.e2e:
        if "say" not in case:
            return {"id": case["id"], "skipped": True}
        # Like the app: start `refine` when "recording" starts; synthesizing the speech stands in for the recording.
        refine = subprocess.Popen([*program(), "refine"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, text=True, env=env)
        with tempfile.TemporaryDirectory() as directory:
            wav = synthesize(case["say"], directory)
            stopped = time.time()
            _, raw = run_script(["transcribe", str(wav)], env=env)
        transcribed = time.time()
        output, _ = refine.communicate(raw, timeout=90)
        code, output = refine.returncode, output.strip()
        cleaned = time.time()
        stages = {"transcribe_ms": round((transcribed - stopped) * 1000),
                  "cleanup_ms": round((cleaned - transcribed) * 1000),
                  "total_ms": round((cleaned - stopped) * 1000)}
    else:
        code, output = run_script(["refine"], text=raw, env=env)
    elapsed = time.time() - started
    failures = check(output, case.get("checks", {}))
    if code == 3:
        failures.insert(0, "cleanup failed (fell back to raw text)")
    elif code == 5:
        failures.insert(0, "the meaning guard used Whisper's text (the cleanup dropped a number or a negation)")
    return {"id": case["id"], "mode": case.get("mode", "default"), "category": case.get("category", "formatting"),
            "raw": raw, "output": output,
            "seconds": round(elapsed, 2), "failures": failures, "passed": not failures, **stages}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--model", default="haiku", help="Claude model (with --cleanup claude)")
    parser.add_argument("--bin", help="run this program instead of dictate.sh (the Rust pipeline's ovt)")
    parser.add_argument("--cleanup", default="claude", choices=["claude", "s1", "openai", "apple"],
                        help="apple: Apple's on-device model (macOS 26+, Apple Intelligence on)")
    parser.add_argument("--case", action="append", help="run only these case ids")
    parser.add_argument("--e2e", action="store_true", help="synthesize speech and run Whisper too")
    parser.add_argument("--engine", default="whisper", choices=["whisper", "apple"],
                        help="with --e2e: the speech engine (apple: SpeechAnalyzer, macOS 26+)")
    parser.add_argument("--transcriber", default="speech", choices=["speech", "dictation"],
                        help="with --engine apple: SpeechTranscriber or DictationTranscriber")
    parser.add_argument("--runs", type=int, default=1, help="repeat each case (flakiness check)")
    parser.add_argument("--jobs", type=int, default=0, help="parallel cases (default 4, or 2 with --e2e)")
    parser.add_argument("--show", action="store_true", help="print every output, not just failures")
    parser.add_argument("--timing", action="store_true", help="with --e2e: median time of each stage after stop")
    parser.add_argument("--command", action="store_true", help="evaluate Command Mode (evals/command_cases.json)")
    parser.add_argument("--cold", action="store_true", help="time a plain one-shot claude -p per case, for comparison")
    args = parser.parse_args()
    global PROGRAM
    if args.bin:
        PROGRAM = str(Path(args.bin).resolve())
    if args.command and args.cleanup in ("s1", "apple"):
        sys.exit("Command Mode needs an engine that follows instructions: --cleanup claude or openai")

    cases = json.loads((COMMAND_CASES if args.command else CASES).read_text())
    if args.case:
        cases = [c for c in cases if c["id"] in args.case]
    jobs = args.jobs or (2 if args.e2e else 4)
    engine = {"claude": args.model, "s1": "s1", "apple": "apple",
              "openai": os.environ.get("OPENAI_MODEL", "openai")}[args.cleanup]
    if args.cleanup == "s1" and run_script(["s1-server", "start"])[0] != 0:
        sys.exit("S1-mini is not installed or did not start (run scripts/install.sh)")
    if args.cleanup == "apple" or (args.e2e and args.engine == "apple"):
        _, status = run_script(["apple", "status"])
        try:
            status = json.loads(status or "{}")
        except json.JSONDecodeError:
            status = {}
        if args.cleanup == "apple" and not status.get("llm", {}).get("available"):
            sys.exit(f"Apple's on-device model is unavailable: {status.get('llm', {}).get('reason') or 'no ovt-apple helper'}")
        speech = status.get("speech", {})
        if args.e2e and args.engine == "apple" and not (speech.get("available") and speech.get("assets") == "installed"):
            sys.exit(f"Apple speech is unavailable (model {speech.get('assets') or 'missing'}; Settings → Speech downloads it)")

    RESULTS.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    speech = f"-{args.engine}{'-' + args.transcriber if args.engine == 'apple' else ''}" if args.e2e else ""
    label = f"{stamp}-{engine}{'-e2e' if args.e2e else ''}{speech}{'-command' if args.command else ''}{'-cold' if args.cold else ''}"
    log_file = RESULTS / f"{label}.log"

    work = [case for case in cases for _ in range(args.runs)]
    with futures.ThreadPoolExecutor(max_workers=jobs) as pool:
        results = list(pool.map(lambda c: run_case(c, args, log_file), work))
    results = [r for r in results if not r.get("skipped")]

    width = max((len(r["id"]) for r in results), default=10)
    for r in results:
        mark = "PASS" if r["passed"] else "FAIL"
        print(f"{mark}  {r['id']:<{width}}  {r['seconds']:>5.1f}s  {r['mode']}")
        if not r["passed"] or args.show:
            for failure in r["failures"]:
                print(f"        - {failure}")
            if args.e2e:
                print("        raw:    " + r["raw"].replace("\n", "\n                "))
            print("        output: " + r["output"].replace("\n", "\n                "))

    passed = sum(r["passed"] for r in results)
    seconds = [r["seconds"] for r in results]
    median = statistics.median(seconds) if seconds else 0
    print(f"\n{passed}/{len(results)} passed ({100 * passed / max(len(results), 1):.0f}%)  "
          f"engine={engine}  median={median:.1f}s{'  e2e speech=' + speech[1:] if args.e2e else ''}")
    for category in sorted({r["category"] for r in results}):
        group = [r for r in results if r["category"] == category]
        print(f"  {category:10} {sum(r['passed'] for r in group)}/{len(group)}")

    report = RESULTS / f"{label}.json"
    report.write_text(json.dumps({"model": engine, "e2e": args.e2e, "passed": passed,
                                  "total": len(results), "median_seconds": median,
                                  "results": results}, indent=2))
    if args.e2e and args.timing and results:
        for stage in ("transcribe_ms", "cleanup_ms", "total_ms"):
            values = [r[stage] for r in results if stage in r]
            print(f"  {stage:14} median {statistics.median(values):6.0f} ms   (min {min(values)}, max {max(values)})")
    print(f"report: {report.relative_to(ROOT)}")
    sys.exit(0 if passed == len(results) else 1)


if __name__ == "__main__":
    main()
