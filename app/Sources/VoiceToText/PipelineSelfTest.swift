import Foundation

/// `VoiceToText --pipeline-selftest <report>`: recordings go through the app's real pipeline (`Dictation`, the bundled
/// `dictate.sh`, the result file, the exit codes) with stand-ins for the speech engine and Claude, so it needs no
/// microphone, model or login. One `OK` or `FAIL` line per check. Pasting isn't part of it (it needs Accessibility).
///
/// Run it through `scripts/test-app.sh`, which points the script at the stand-ins and at a temporary HOME. Settings are
/// kept in a store of their own (`AppSettings.store`), so the real ones are untouched.
enum PipelineSelfTest {
    /// What one case found.
    private struct Run {
        var outcome: Dictation.Outcome?
        var states: [Dictation.State] = []
        var recordingDeleted = false
        /// What the stand-in Claude was sent (its `FAKE_CLAUDE_DUMP`), decoded; "" when it wasn't asked.
        var sent = ""
        /// Result and key files the run left in the work folder.
        var leftovers: [String] = []
    }

    private struct Case {
        let name: String
        var job: Dictation.Job = .dictation
        var mode: DictationMode = .default
        var seconds = 1.0
        var plan: CommandPlan?
        var environment: [String: String] = [:]
        /// What reading the screen "found" for this case.
        var screen: ScreenContext.Snapshot?
        /// A snippets file for this case (the other cases have none: HOME is the test's own).
        var snippets: [[String: String]] = []
        var settings: (AppSettings) -> Void = { _ in }
        /// Reports each check with `check(name, passed, detail)`.
        let verify: (Run, (String, Bool, String) -> Void) -> Void
    }

    private static let target = PasteTarget(pid: 0, bundleID: nil, appName: "Self-test", window: nil, windowTitle: nil,
                                            isSecure: false)
    /// What scripts/testdata/fake-ovt-apple "hears" in every recording (test-app.sh sets it): long enough to be cleaned
    /// up, since the script leaves anything under four words alone.
    private static let heard = ProcessInfo.processInfo.environment["FAKE_APPLE_TEXT"] ?? ""

    static func run(dictation: Dictation, report: URL, completion: @escaping () -> Void) {
        var lines: [String] = []
        func write() {
            try? lines.joined(separator: "\n").appending("\n").write(to: report, atomically: true, encoding: .utf8)
        }
        // Without the stand-ins this would call the real Claude with made-up text, on the user's subscription.
        let environment = ProcessInfo.processInfo.environment
        guard environment["VTT_CLAUDE_BIN"]?.hasSuffix("fake-claude") == true,
              environment["VTT_APPLE_HELPER"]?.hasSuffix("fake-ovt-apple") == true,
              heard.split(separator: " ").count >= 4 else {
            lines.append("FAIL setup: run scripts/test-app.sh (it points the script at the stand-ins for Claude and the speech engine)")
            write()
            return completion()
        }

        let settings = AppSettings.shared
        settings.claudeModel = "selftest"
        lines.append("\(UserDefaults.standard.string(forKey: "claudeModel") != "selftest" ? "OK  " : "FAIL") "
            + "the real settings are untouched")

        var remaining = cases
        func next() {
            guard !remaining.isEmpty else {
                AppSettings.removeSelfTestStore()
                dictation.onStateChange = nil
                dictation.onFinish = nil
                write()
                return completion()
            }
            let test = remaining.removeFirst()
            run(test, dictation: dictation, settings: settings, directory: report.deletingLastPathComponent()) { result in
                test.verify(result) { name, passed, detail in
                    lines.append("\(passed ? "OK  " : "FAIL") \(test.name): \(name)\(passed || detail.isEmpty ? "" : " (\(detail))")")
                }
                write() // after every case, so a hang still leaves a report
                next()
            }
        }
        next()
    }

    private static func run(_ test: Case, dictation: Dictation, settings: AppSettings, directory: URL,
                            completion: @escaping (Run) -> Void) {
        // The same starting point for every case: Claude cleans up, nothing replaces it when it fails.
        settings.refine = true
        settings.cleanupEngine = "claude"
        settings.commandEngine = "claude"
        settings.claudeModel = "haiku"
        settings.s1Fallback = false
        settings.speechEngine = "apple"
        settings.logText = false
        settings.screenContext = false
        settings.sendIt = false
        test.settings(settings)
        var environment = test.environment
        let snippets = directory.appendingPathComponent("selftest-snippets.json")
        try? FileManager.default.removeItem(at: snippets)
        if !test.snippets.isEmpty, let data = try? JSONSerialization.data(withJSONObject: test.snippets) {
            try? data.write(to: snippets)
            environment["VTT_SNIPPETS_FILE"] = snippets.path
        }
        let dump = directory.appendingPathComponent("selftest-claude-message.txt")
        try? FileManager.default.removeItem(at: dump)
        environment["FAKE_CLAUDE_DUMP"] = dump.path
        dictation.testEnvironment = environment

        let wav = directory.appendingPathComponent("selftest-\(UUID().uuidString).wav")
        writeRecording(to: wav, seconds: test.seconds)
        var result = Run()
        var done = false
        func finish() {
            guard !done else { return }
            done = true
            result.recordingDeleted = !FileManager.default.fileExists(atPath: wav.path)
            // A pre-started Claude gets one JSON line (the text is in message.content); a one-shot call gets the text.
            result.sent = ((try? String(contentsOf: dump, encoding: .utf8)) ?? "").components(separatedBy: "\n").map { line in
                let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
                return ((message?["message"] as? [String: Any])?["content"] as? String) ?? line
            }.joined(separator: "\n")
            try? FileManager.default.removeItem(at: wav)
            // The files are removed as the script exits, just before the result is reported.
            result.leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: Dictation.workDirectory.path)) ?? [])
                .filter { $0.hasPrefix("result-") || $0.hasPrefix("key-") }
            completion(result)
        }
        dictation.onStateChange = { result.states.append($0) }
        dictation.onFinish = { outcome in
            result.outcome = outcome
            // `finish` sets the state before it reports; one turn of the run loop later everything has settled.
            DispatchQueue.main.async { finish() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { finish() }
        dictation.process(recording: wav, job: test.job,
                          context: DictationContext(mode: test.mode, appName: "Self-test", bundleID: nil),
                          target: target, plan: test.plan, screen: test.screen)
    }

    /// A 16 kHz mono 16-bit WAV of silence: the stand-in speech engine doesn't listen, only the length matters.
    private static func writeRecording(to url: URL, seconds: Double) {
        let bytes = UInt32(seconds * 16_000) * 2
        var data = Data()
        func text(_ value: String) { data.append(contentsOf: Array(value.utf8)) }
        func number32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func number16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); number32(36 + bytes); text("WAVE")
        text("fmt "); number32(16); number16(1); number16(1); number32(16_000); number32(32_000); number16(2); number16(16)
        text("data"); number32(bytes)
        data.append(Data(count: Int(bytes)))
        try? data.write(to: url)
    }

    private static func names(_ states: [Dictation.State]) -> String {
        states.map { "\($0)" }.joined(separator: " → ")
    }

    /// The checks every case shares: the stages it went through, and nothing left behind.
    private static func common(_ run: Run, states: [Dictation.State], _ check: (String, Bool, String) -> Void) {
        check("stages", run.states == states, "\(names(run.states)), want \(names(states))")
        check("recording deleted", run.recordingDeleted, "")
        check("no result or key file left", run.leftovers.isEmpty, run.leftovers.joined(separator: " "))
    }

    private static func text(_ run: Run) -> Dictation.Result? {
        if case .text(let result)? = run.outcome { return result }
        return nil
    }

    private static func command(_ run: Run) -> Dictation.CommandResult? {
        if case .command(let result)? = run.outcome { return result }
        return nil
    }

    private static func describe(_ outcome: Dictation.Outcome?) -> String {
        switch outcome {
        case .text(let result)?:
            "text [\(result.text)] engine=\(result.details.engine) error=\(result.details.error) "
                + "failed=\(result.cleanupFailed) fallback=\(result.offlineFallback) prestarted=\(result.timing.prestarted) "
                + "return=\(result.pressReturn)"
        case .command(let result)?:
            "command [\(result.text)] engine=\(result.details.engine) error=\(result.details.error) failed=\(result.failed)"
        case .noSpeech?: "no speech"
        case .cancelled?: "cancelled"
        case .failed(let message)?: "failed: \(message)"
        case .refused(let message)?: "refused: \(message)"
        case nil: "nothing within 60 s"
        }
    }

    private static func selectionPlan(_ selected: String) -> CommandPlan {
        CommandPlan(target: .selection, text: selected,
                    session: CommandSession(target: target, original: selected, startedAs: .selection),
                    expectedSelection: selected, source: .ax)
    }

    private static let onScreen = ScreenContext.Snapshot(title: "Siobhan - Slack", before: "Morning, Siobhan here.", after: "")
    private static let address = [["trigger": "my address", "text": "221B Baker Street\nLondon"]]
    private static let withCleanup: [Dictation.State] = [.starting, .transcribing, .polishing, .idle]
    private static let withoutCleanup: [Dictation.State] = [.starting, .transcribing, .idle]

    private static let cases: [Case] = [
        Case(name: "Claude cleanup") { run, check in
            let result = text(run)
            // The stand-in Claude answers with the transcript in capitals.
            check("cleaned text", result?.text == heard.uppercased(), describe(run.outcome))
            check("Whisper's text kept for the swap", result?.raw == heard && result?.details.raw == heard,
                  "raw=[\(result?.raw ?? "")] details.raw=[\(result?.details.raw ?? "")]")
            check("engine reported", result?.details.engine == "claude" && result?.cleanupFailed == false
                && result?.offlineFallback == false, describe(run.outcome))
            check("Claude was started before the transcript", result?.timing.prestarted == true, "")
            check("speech engine recorded", result?.timing.speechEngine == "file", result?.timing.speechEngine ?? "")
            common(run, states: withCleanup, check)
        },
        Case(name: "cleanup off", settings: { $0.refine = false }) { run, check in
            let result = text(run)
            check("text unchanged", result?.text == heard && result?.cleanupFailed == false, describe(run.outcome))
            check("no model ran", result?.details.engine == "none" && result?.timing.prestarted == false,
                  describe(run.outcome))
            common(run, states: withoutCleanup, check)
        },
        Case(name: "raw mode", mode: .raw) { run, check in
            let result = text(run)
            check("text unchanged", result?.text == heard && result?.cleanupFailed == false, describe(run.outcome))
            check("no model ran", result?.details.engine == "none", describe(run.outcome))
            common(run, states: withoutCleanup, check)
        },
        Case(name: "Claude at its limit", environment: ["FAKE_MODE": "limit"]) { run, check in
            let result = text(run)
            check("Whisper's text is used", result?.text == heard && result?.cleanupFailed == true
                && result?.offlineFallback == false, describe(run.outcome))
            check("the reason reaches the app", result?.details.error == "limit" && result?.details.resets.isEmpty == false,
                  "error=\(result?.details.error ?? "") resets=\(result?.details.resets ?? "")")
            check("overlay message", result.flatMap { Dictation.problemDescription($0.details, engine: "claude") }?
                .hasPrefix("Claude limit reached, resets ") == true, "")
            common(run, states: withCleanup, check)
        },
        Case(name: "Claude at its limit, on-device fallback", environment: ["FAKE_MODE": "limit"],
             settings: { $0.s1Fallback = true }) { run, check in
            let result = text(run)
            // The stand-in for Apple's model appends " (apple)".
            check("the on-device model cleaned up", result?.text == heard + " (apple)" && result?.offlineFallback == true
                && result?.cleanupFailed == false, describe(run.outcome))
            check("engine and reason reported", result?.details.engine == "apple" && result?.details.error == "limit",
                  describe(run.outcome))
            common(run, states: withCleanup, check)
        },
        Case(name: "Apple cleanup", settings: { $0.cleanupEngine = "apple" }) { run, check in
            let result = text(run)
            check("cleaned text", result?.text == heard + " (apple)" && result?.cleanupFailed == false
                && result?.offlineFallback == false, describe(run.outcome))
            check("engine reported", result?.details.engine == "apple", describe(run.outcome))
            common(run, states: withCleanup, check)
        },
        Case(name: "on-device cleanup in a code app", mode: .code, settings: { $0.cleanupEngine = "apple" }) { run, check in
            let result = text(run)
            check("text unchanged", result?.text == heard && result?.cleanupFailed == false, describe(run.outcome))
            common(run, states: withoutCleanup, check)
        },
        Case(name: "a few words", environment: ["FAKE_APPLE_TEXT": "Hello there."]) { run, check in
            let result = text(run)
            // Under four words the script doesn't ask a model; the Claude started for it must still go away.
            check("text unchanged", result?.text == "Hello there." && result?.cleanupFailed == false, describe(run.outcome))
            check("no model ran", result?.details.engine == "none", describe(run.outcome))
            common(run, states: withCleanup, check)
        },
        Case(name: "a snippet's trigger", environment: ["FAKE_APPLE_TEXT": "My address."], snippets: address) { run, check in
            let result = text(run)
            check("the snippet's text", result?.text == "221B Baker Street\nLondon" && result?.cleanupFailed == false,
                  describe(run.outcome))
            check("no model ran", result?.details.status == "snippet" && result?.details.engine == "none",
                  "status=\(result?.details.status ?? "") " + describe(run.outcome))
            common(run, states: withCleanup, check)
        },
        Case(name: "a snippet inside a sentence",
             environment: ["FAKE_APPLE_TEXT": "Please send the parcel to my address today."], snippets: address) { run, check in
            let result = text(run)
            // The stand-in Claude answers in capitals; the snippet goes in afterwards, as saved.
            check("cleaned, then the snippet put in", result?.text == "PLEASE SEND THE PARCEL TO 221B Baker Street\nLondon TODAY."
                && result?.details.engine == "claude", describe(run.outcome))
            common(run, states: withCleanup, check)
        },
        Case(name: "on-screen context off (the default)", screen: onScreen) { run, check in
            check("cleaned as usual", text(run)?.text == heard.uppercased(), describe(run.outcome))
            check("nothing from the screen is sent", !run.sent.isEmpty && !run.sent.contains("<screen")
                && !run.sent.contains("Siobhan"), "")
            common(run, states: withCleanup, check)
        },
        Case(name: "on-screen context on", screen: onScreen, settings: { $0.screenContext = true }) { run, check in
            check("cleaned as usual", text(run)?.text == heard.uppercased(), describe(run.outcome))
            check("the title and the text around the cursor are sent", run.sent.contains("<screen title=\"Siobhan - Slack\">")
                && run.sent.contains("<before_cursor>\nMorning, Siobhan here.\n</before_cursor>")
                && run.sent.contains("<transcript>\n\(heard)\n</transcript>"), "")
            common(run, states: withCleanup, check)
        },
        Case(name: "on-screen context with cleanup on this Mac", screen: onScreen,
             settings: { $0.screenContext = true; $0.cleanupEngine = "apple" }) { run, check in
            check("cleaned on this Mac", text(run)?.details.engine == "apple", describe(run.outcome))
            check("Claude isn't asked, so nothing is sent", run.sent.isEmpty, "")
            common(run, states: withCleanup, check)
        },
        Case(name: "on-screen context with a command", job: .command, plan: selectionPlan("hello world"), screen: onScreen,
             settings: { $0.screenContext = true }) { run, check in
            check("the command ran", command(run)?.failed == false, describe(run.outcome))
            check("a command gets no screen context", !run.sent.isEmpty && !run.sent.contains("<screen"), "")
            common(run, states: withCleanup, check)
        },
        Case(name: "\"send it\" in a chat app", mode: .chat,
             environment: ["FAKE_APPLE_TEXT": "See you at the station tomorrow morning. Send it."],
             settings: { $0.sendIt = true }) { run, check in
            let result = text(run)
            // Chat style: a one-line message has no full stop at the end.
            check("the message without those words", result?.text == "SEE YOU AT THE STATION TOMORROW MORNING"
                && result?.raw == "See you at the station tomorrow morning.", describe(run.outcome))
            check("Return is asked for", result?.pressReturn == true, describe(run.outcome))
            check("Claude never saw \"send it\"", !run.sent.isEmpty && !run.sent.lowercased().contains("send it"), "")
            common(run, states: withCleanup, check)
        },
        Case(name: "\"send it\" alone", mode: .chat, environment: ["FAKE_APPLE_TEXT": "Send it."],
             settings: { $0.sendIt = true }) { run, check in
            let result = text(run)
            check("only Return, no text", result?.text == "" && result?.pressReturn == true, describe(run.outcome))
            check("Claude isn't asked", run.sent.isEmpty, "")
            common(run, states: withoutCleanup, check)
        },
        Case(name: "\"send it\" with the setting off, or outside chat", mode: .chat,
             environment: ["FAKE_APPLE_TEXT": "See you at the station tomorrow morning. Send it."]) { run, check in
            let result = text(run)
            check("the words stay, and Return isn't pressed", result?.text.contains("SEND IT") == true
                && result?.pressReturn == false, describe(run.outcome))
            common(run, states: withCleanup, check)
        },
        Case(name: "recording too short", seconds: 0.2) { run, check in
            var noSpeech = false
            if case .noSpeech? = run.outcome { noSpeech = true }
            check("no speech", noSpeech, describe(run.outcome))
            common(run, states: withoutCleanup, check)
        },
        Case(name: "speech engines fail",
             environment: ["FAKE_APPLE_FAIL": "speech", "VTT_WHISPER_MODEL": "/nonexistent/model.bin"]) { run, check in
            var failed = false
            if case .failed("Transcription failed")? = run.outcome { failed = true }
            check("reported as a failure", failed, describe(run.outcome))
            common(run, states: withoutCleanup, check)
        },
        Case(name: "command on a selection", job: .command, plan: selectionPlan("hello world")) { run, check in
            let result = command(run)
            // The stand-in answers "ORIGINAL [INSTRUCTION]": the plan's text and the spoken instruction both arrived.
            check("new text", result?.text == "HELLO WORLD [\(heard.uppercased())]" && result?.failed == false,
                  describe(run.outcome))
            check("instruction and engine reported", result?.instruction == heard && result?.details.engine == "claude",
                  describe(run.outcome))
            check("Claude was started before the instruction", result?.timing.prestarted == true, "")
            common(run, states: withCleanup, check)
        },
        Case(name: "command with Claude at its limit", job: .command, plan: selectionPlan("hello world"),
             environment: ["FAKE_MODE": "limit"]) { run, check in
            let result = command(run)
            check("nothing to paste", result?.failed == true && result?.text.isEmpty == true, describe(run.outcome))
            check("the reason reaches the app", result?.details.error == "limit", describe(run.outcome))
            common(run, states: withCleanup, check)
        },
        Case(name: "command without a plan", job: .command) { run, check in
            var failed = false
            if case .failed("Couldn't read the selection")? = run.outcome { failed = true }
            check("reported as a failure", failed, describe(run.outcome))
            common(run, states: withoutCleanup, check)
        },
    ]
}
