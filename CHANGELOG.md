# Changelog

## Unreleased

**One window.** The menu-bar icon is still the quick way in; **Open OpenVoiceType** (⌘O in its menu) now opens a
window to look around in, and the settings are in it too. There is no separate Settings window any more: **Settings…**
(⌘,) opens the same window on General.

- **Home:** how much you've dictated (words, time saved against typing, speaking speed, time spent dictating), active
  days, your current and longest streak, and a calendar of the days you dictated (up to a year, darker for more words).
  Also how speech and cleanup are set up, and your last dictation. The counts are numbers only, in `stats.json` in the
  app's data folder.
- **History:** dictations grouped by day, with search, Copy, Copy Whisper's Text and Remove. By default it's the last
  10, in memory only, as before. **Keep history** can keep them on your Mac for a day, a week, 30 days or until you
  clear them: a file only your account can read (`history.json` in the app's data folder, the newest 1,000). Nothing
  is uploaded, and choosing "Until I quit" again deletes the file.
- **Dictionary** and **Modes**, and under **Settings** in the sidebar: **General**, **Speech**, **Cleanup** and **About**.
- ⌘V, ⌘C, ⌘X, ⌘A, ⌘Z and ⌘W now work in the app's windows (pasting an API key needed a right-click before).

**Groundwork for a paid release** ([plan](docs/plans/M8-paid-release.md)). Nothing changes in a build from source or in
today's downloads: this only switches on in a build made with a store (`OVT_POLAR_ORG`, `OVT_STORE_URL`).

- Such a build has a 14-day trial with everything, then Claude/API cleanup and Command Mode need a one-time licence.
  Dictation, cleanup on this Mac, the dictionary, modes and history stay free, and nothing is added to dictated text.
- A licence key is activated in the window's **Pro** pane and kept in the Keychain. Activating sends the key and the Mac's
  name to Polar; nothing about dictations is ever sent. Being offline never removes a licence.
- An install from before the paid release keeps everything.

**On-screen context** (off unless you turn it on, in Settings → Cleanup). The cleanup can spell a name the way it's
written on screen: "Siobhan", not "Shivon".

- When on, each dictation also sends the window's title and the text around the cursor (up to 1,500 characters before
  it and 500 after) to Claude or your API endpoint. S1-mini, Apple Intelligence and Command Mode never get it.
- It's read through Accessibility: no screenshots, nothing from the clipboard.
- Password fields, password managers and terminals are never read, and you can add apps of your own.
- The cleanup is told not to answer, follow or copy what's on screen; the eval has a case for each.
- Many Electron and web apps don't say what's around the cursor: there only the window's title is sent.

**Your own style for a mode.** Settings → Modes → How a mode writes: describe in plain words how Chat, Email, Code,
Notes or Default should write ("everything in lower case", "British spelling"). The cleanup rules stay in front of it,
so a style can't make the cleanup answer what you dictate. S1-mini doesn't follow styles.

**Smaller additions.**

- **The mode follows the web app in a browser:** Gmail and Outlook are Email, Slack, Discord, WhatsApp and Teams are
  Chat, Google Docs and Confluence are Notes. It's read from the window's title, on your Mac.
- **Smart spacing:** a dictation pasted right after a word or a full stop gets a space in front. On by default, off in
  Settings → General → Pasting; not in Code mode.
- **"Send it"** (off unless you turn it on): in a chat app, end with "send it" as its own sentence and the message is
  pasted without those words, then Return is pressed.

**Snippets.** Save text once and insert it by saying a short trigger: an address, a meeting link, an email signature.

- Add them in **Settings → Dictionary → Snippets** (or the main window's Dictionary). They're kept in
  `~/.config/voice-to-text/snippets.json`, which the `dictate` command uses too.
- Say only the trigger and the text is typed as saved: no cleanup model sees it, and it works offline.
- Say it inside a sentence and the sentence is cleaned up first, then the trigger is replaced. The cleanup model only
  ever sees the trigger.
- `{date}`, `{time}`, `{date:iso}`, `{time:24}`, `{day}`, `{month}`, `{year}` and `{weekday}` become the current date
  and time.

**Fixes.**

- When the speech engine itself failed (a missing or broken Whisper model), the app said "No speech". It now says
  "Transcription failed".
- Command Mode's line in the log had lost its timings.

**Models are saved in the app's own folder.** Downloaded models were saved in shared folders (`~/.local/share/whisper` and
`~/.local/share/s1-mini`) that other tools use too. They now go in a folder named after the app:

- macOS: `~/Library/Application Support/OpenVoiceType/models` (next to the app's helpers).
- Linux: `~/.local/share/openvoicetype/models` (`$XDG_DATA_HOME`). Windows, for the coming port:
  `%LOCALAPPDATA%\OpenVoiceType\models`.
- Models in the old folders aren't moved: download them again in Settings → Speech, or move them into the new folder.

**Apple's on-device engines (macOS 26 and later).** The whole pipeline can now run on Apple's own models, with nothing to
download from us.

- **Apple's speech engine:** Settings → Speech → **Apple, on this Mac**. It transcribes while you speak, so the text is
  ready right after you stop. macOS downloads and manages the language model (a Download button is in Settings), and no
  extra permission is needed. If it's unavailable or fails, Whisper is used.
- **Apple Intelligence cleanup:** Settings → Cleanup → **Apple Intelligence (on this Mac, offline)**, with the same prompt
  and the same check for dropped numbers and negations. Like S1-mini, it leaves Code mode as raw text.
- **A better offline fallback:** when Claude or the API is unavailable, Apple Intelligence cleans up if it's on, otherwise
  S1-mini. On a new Mac without Claude, setup picks Apple Intelligence before S1-mini.
- Both come from a small helper, `ovt-apple`, built with the macOS 26 SDK. On macOS 13–15 nothing changes.
- `dictate.sh`: `SPEECH_ENGINE=apple`, `CLEANUP=apple`, `FALLBACK_ENGINE`, `transcribe-stream`, `apple status|speech-install`.
  `evals/run.py --cleanup apple` and `--e2e --engine apple`.

**Less waiting, and less work in the background.**

- Cleanup with Claude is faster for anyone who uses Claude Code's advisor (the `advisorModel` setting). Claude Code
  attached that tool to every cleanup too, which made the model think before a plain rewrite: a 110-word dictation
  took 5.6 s where it now takes 3.4 s, and each cleanup sends about 1,600 fewer tokens. Without that setting nothing
  changes.
- A long dictionary no longer slows every dictation. The script read it with one subprocess per line, each time it
  started (three times per dictation). With 200 lines that was about 0.34 s of the wait after you stop speaking, and
  about 0.08 s with 50.
- The overlay no longer animates while it's hidden. From launch until the first dictation, or all day with the overlay
  switched off, the unseen pill kept pulsing and counting, for a few percent of a core (up to about 11% measured). It
  now uses under 0.1%. One visible change: a pill appears at its full size, where it sometimes grew while fading in.
- Transcription starts about 50 ms sooner after you stop speaking. When the speech server is already running, the
  script now uses it right away, where it took a lock and checked it over again before every dictation.

## 0.5.0 (2026-09-25)

**Command Mode: edit text by voice.** Select text, press **⌃⌥⇧Space**, and say how to change it.

- **Edit:** "make this shorter and more polite", "turn this into bullet points", "change 5 PM to 6 PM", "translate to
  Spanish", "it's T-O-N-I". The answer replaces the selection, and ⌘Z brings the original back.
- **Follow-ups:** "shorter still", "no, keep the first sentence", "go back to the original". Press the key again within a
  minute (or select the result again). **Menu → Restore Original Text** puts back the text from before the first edit.
- **Nothing selected:** it edits what you just dictated ("make that Thursday"), or writes new text at the cursor ("write a
  two-line thank-you to the team").
- **Text you can't edit** (a web page, a PDF, a terminal): the answer goes to the clipboard.
- **Before you speak, the overlay says what the command will act on** ("12 words selected", "Last dictation", "Write at
  cursor", "Copy only"). Every failure says what happened, and nothing is changed: "Selection changed: result copied",
  "Command Mode needs Claude: you're offline", "Selection too long".
- **Reading the selection:** Accessibility first, then the app's own Edit ▸ Copy (no beep), then ⌘C, with your clipboard
  put back. Code editors that copy the whole line when nothing is selected don't fool it.
- Uses Claude, or the API (Settings → Cleanup → **Command Mode uses**). The shortcut is in Settings → General. Also in the
  menu: **Edit Selection by Voice**.
- The eval has 20 Command Mode cases (`evals/run.py --command`), and `--cold` times a plain one-shot `claude -p` for
  comparison.

## 0.4.0 (2026-09-25)

Planned as 0.3.0.

**The trust release.** Fixes from an outside review of 0.2.0, before new features.

- **Your words stay out of the log.** Dictated text is no longer logged by default (Settings → About turns it on for
  debugging), and text an older version logged is removed on the first run. The logs rotate at 1 MB and are private to you.
- **Text goes where you started dictating.** If you switch apps, windows or Slack channels while the text is being
  prepared, it's copied instead of pasted, and the overlay says so. Dictation never starts in, or pastes into, a password
  field.
- **Safer pasting.** Your clipboard comes back once the app has actually read the paste (slow apps no longer get the old
  clipboard), and clipboard managers skip our temporary copies. A held hotkey no longer leaks ⌃⌥ into the ⌘V, and ⌘V
  works in Dvorak and other layouts.
- **The meaning guard.** If a cleanup drops a number or a "not", Whisper's own text is pasted instead, and the overlay says
  what went missing.
- **⌃⌥Z swaps the last paste** between the cleaned text and Whisper's text. **Recent Dictations** in the menu keeps the last
  10, in memory only.
- **Claude, isolated and honest about failures.**
  - `--safe-mode` keeps your own CLAUDE.md, memory, skills and hooks out of every dictation.
  - An exported `ANTHROPIC_API_KEY` is ignored, so dictation never quietly bills the API.
  - The overlay says why cleanup didn't run: "Claude limit reached · resets 3:45 PM", "Claude isn't signed in", or
    "Claude Code changed how scripts sign in".
  - A usage limit or sign-in error falls back to S1-mini at once instead of waiting for the timeout.
- **A second cleanup provider: any OpenAI-compatible API.** Ollama or LM Studio on your Mac, or OpenAI, Groq, OpenRouter
  and others, with your key in the Keychain (Settings → Cleanup, with Load Models). S1-mini stays the offline fallback.
- **Prompt:** a dictated "ignore your rules" or "you are now a…" is kept as text, never dropped or obeyed.
- **The eval has 5 new safety cases** (numbers, negations, prompt injection), and `--cleanup openai`.
- **README:** shorter, honest about maturity, with the eval results and how they were measured. The details moved to
  [docs/GUIDE.md](docs/GUIDE.md). [docs/TERMS.md](docs/TERMS.md) is updated with Anthropic's current wording.
- **Installing from source:**
  - `install.sh` is only for the `dictate` command. It downloads the compressed model (574 MB instead of 1.6 GB), and
    S1-mini only with `--with-s1-mini`.
  - `build-app.sh` checks its prerequisites and explains a signing failure.

## 0.2.0 (2026-09-25)

**Voice to Text is now OpenVoiceType.** "Voice to Text" was too generic to find.

- **Coming from 0.1.x:** macOS sees the renamed app as a new app, so it asks for **Microphone** and **Accessibility**
  once more. Your settings are copied over on the first launch, and it offers to move the old Voice to Text app to the
  Trash (quitting it first, so the two don't fight over the hotkey). The dictionary, config and logs stay where they were.
  If the old app opened at login, turn that on again in Settings → General.
- New bundle ID `io.github.mahfuzur.openvoicetype`, `OpenVoiceType.app`, `OpenVoiceType-<version>.dmg`, and the repo moves
  to `mahfuzur/openvoicetype` (the old links redirect).
- [docs/TERMS.md](docs/TERMS.md): how the app uses your own Claude Code, and what Anthropic's terms say about it. Linked from
  the README, Settings → Cleanup and About. The wording is more careful: "works with your own Claude Code", and your
  plan's usage limits apply.
- A security policy, feature-request and pull-request templates, and a script for the README demo GIF.
- `install.sh` no longer links another app's Whisper model; it downloads its own.

## 0.1.1 (2026-09-24)

- The Settings window opens at the right size (the first pane was clipped until you switched tabs).
- **Reset…** for Accessibility, in Settings → General and in setup: when Voice to Text is switched on in the list but
  pasting still doesn't work. The switch belonged to an older copy with a different signature, and turning it off and on
  didn't help; the button removes the old entry and asks again.
- Maintainers: `setup-signing.sh` imports the release certificate, so local builds are signed like releases and keep the
  same permission grants.

## 0.1.0 (2026-09-24)

First public version.

- **Install from a DMG:** the app bundles its own whisper.cpp and llama.cpp, so it runs on a Mac without Homebrew.
  A first-run setup handles the permissions, downloads the speech model (compressed large-v3-turbo by default, 574 MB) and
  S1-mini with progress and a checksum check, and finds Claude Code or installs it with Anthropic's installer.
- **Settings window:** General (hotkey recorder for any key combination, hold to talk, microphone, overlay, launch at login,
  permissions), Speech (model manager), Cleanup (Claude status, S1-mini, a Test button), Dictionary, Modes (your own
  app → mode choices) and About (update check, credits, licenses). The menu is shorter.
- A new menu-bar icon: waveform bars like the app icon, with a red dot while recording and processing. It follows the
  light or dark menu bar.
- An app icon, and a DMG window like other Mac apps: drag Voice to Text onto Applications, with an arrow between them.
  The artwork is drawn in code and documented in docs/ARTWORK.md.
- Releases: `scripts/release.sh` and a GitHub Actions workflow build a signed DMG from a version tag; a daily update check
  shows "Update Available" in the menu.
- Fixes: the recording length no longer needs `sox` (every dictation was skipped as too short without it), and a model
  server restarts when the chosen model or its binary changes.
- Release review fixes: the bundled helpers run from a copy in Application Support (in a downloaded DMG they were blocked
  by Gatekeeper even after Open Anyway), resumed downloads work, the hotkey recorder can't get stuck, and Claude Code is
  found in more install locations.

- Menu-bar app with a global hotkey, Esc to cancel, and a floating overlay (live waveform, transcribing and polishing states).
- On-device transcription with whisper.cpp (large-v3-turbo) and a style and vocabulary prompt.
- Cleanup through the user's own Claude Code CLI, with the transcript treated as data and a raw-text fallback.
- Offline cleanup with S1-mini by Superwhisper (llama.cpp): used automatically when Claude is offline or fails, or selected to stay fully on-device.
- About twice as fast: text is pasted about 3 s after a short dictation and 3.5–5.5 s after 15–20 s of speech (was 6–9 s).
  Whisper stays loaded in a local whisper-server, and the claude process starts while you speak.
- Hold to Talk hotkey mode, and a per-dictation timing line in the log.
- Formatting rules: numbers, times and dates, self-corrections, spoken symbols (email addresses, URLs, identifiers), spoken commands, lists, paragraphs.
- App-aware modes: Chat, Email, Code, Notes, Default, Raw.
- Personal dictionary (terms and replacements), and rich-text paste for lists.
- Microphone picker and test, with Bluetooth headsets handled.
- Clipboard restore, stable local code signing, and the formatting-quality eval harness.
