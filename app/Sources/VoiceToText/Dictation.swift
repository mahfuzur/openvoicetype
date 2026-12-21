import Foundation

/// The dictation pipeline: records in-process (for live levels), then runs the bundled
/// dictate.sh in two stages, `transcribe <wav>` and `refine` (stdin), so the UI can show each stage.
///
/// Speed (M3): when recording starts, `refine` is already launched (it starts Claude, then waits for the transcript)
/// and `whisper-server` is loaded, so neither startup cost is paid after you stop speaking. With Apple's speech engine
/// (M5.6) `transcribe-stream` is launched instead, and the recording is fed to it while you speak.
///
/// Where the text goes is decided when recording starts (v0.3.0): the frontmost app and window (`PasteTarget`), and the
/// mode for that app. The app delegate checks the target again before pasting.
final class Dictation {
    enum State { case idle, starting, recording, transcribing, polishing, testingMic }
    /// A dictation (clean up and paste what you said), or a Command Mode instruction (do what you said to the selection).
    enum Job { case dictation, command }

    /// Stage timings for one dictation, for the `APP TIMING` log line.
    struct Timing {
        let stoppedAt: Date
        var transcribeMs = 0
        var cleanupMs = 0
        /// The transcript went to a `refine` started when recording began.
        var prestarted = false
        /// The speech engine: whisper, apple (live), or file (Apple's selected; `transcribe` chose for the WAV).
        var speechEngine = "whisper"
        /// How long the recording ran, for the usage counts.
        var speechSeconds = 0.0
    }

    /// What `refine` reported (its VTT_RESULT_FILE): the engine that cleaned up, why the online engine failed, and the
    /// meaning guard's reason with the cleanup it turned down.
    struct CleanupDetails: Decodable {
        var status = ""
        /// claude, openai, s1, apple or none.
        var engine = ""
        /// limit, auth, auth-mismatch, offline, timeout, config or error; empty when nothing failed.
        var error = ""
        var resets = ""
        var guardReason = ""
        var rejected = ""
        /// Whisper's text after the dictionary and output filter: what "swap to Whisper's text" pastes.
        var raw = ""

        enum CodingKeys: String, CodingKey { case status, engine, error, resets, guardReason = "guard", rejected, raw }

        init() {}
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            func value(_ key: CodingKeys) -> String { (try? container.decode(String.self, forKey: key)) ?? "" }
            status = value(.status)
            engine = value(.engine)
            error = value(.error)
            resets = value(.resets)
            guardReason = value(.guardReason)
            rejected = value(.rejected)
            raw = value(.raw)
        }
    }

    struct Result {
        let text: String
        /// Whisper's transcript, before any cleanup.
        let raw: String
        /// Cleanup was expected but didn't happen: the text is Whisper's.
        let cleanupFailed: Bool
        /// The online engine was unavailable and S1-mini cleaned the text up instead.
        let offlineFallback: Bool
        let details: CleanupDetails
        let context: DictationContext
        let target: PasteTarget
        let timing: Timing
        /// The dictation ended with "send it" (chat apps, opt-in): press Return after pasting. With an empty `text`
        /// that was all that was said: only Return.
        var pressReturn = false
    }

    /// A finished Command Mode instruction: the new text, or a failure (the reason is in `details`).
    struct CommandResult {
        let text: String
        let instruction: String
        let failed: Bool
        let details: CleanupDetails
        let plan: CommandPlan
        let context: DictationContext
        let timing: Timing
    }

    enum Outcome {
        case text(Result)
        case command(CommandResult)
        case noSpeech
        case cancelled
        case failed(String)
        /// Not an error: dictation isn't allowed here (a password field).
        case refused(String)
    }

    private(set) var state: State = .idle {
        didSet { onStateChange?(state) }
    }
    private(set) var job: Job = .dictation
    /// For a command: what it acts on, decided by the app once it has read the selection (just after the key press).
    var commandPlan: CommandPlan?
    /// For a command the app decided not to run (a selection too long): the message. The command ends with `.refused`
    /// whenever it's set, whether it's still recording or already transcribing.
    var commandRefusal: String? {
        didSet { if commandRefusal != nil, state == .starting || state == .recording { cancel() } }
    }

    var onStateChange: ((State) -> Void)?
    var onLevel: ((Float) -> Void)?
    var onFinish: ((Outcome) -> Void)?
    /// The app and mode that will receive the text, asked when recording starts (the target's window title says which
    /// web app a browser shows).
    var contextProvider: ((PasteTarget) -> DictationContext)?

    /// The mic used by the current or most recent recording.
    var deviceName: String { recorder.deviceName }

    private let scriptURL: URL
    private let settings = AppSettings.shared
    private let recorder = Recorder()
    private var maxDurationTimer: Timer?
    private let maxDuration: TimeInterval = 300
    /// The pipeline self-test: variables for the script that win over the settings (a fake Claude's mode, a missing
    /// Whisper model). While it's set, the real helpers, Claude CLI and Whisper model are left out, so a test can't
    /// reach them.
    var testEnvironment: [String: String]?
    static let workDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("voice-to-text")
    private let recordingURL = Dictation.workDirectory.appendingPathComponent("app-recording.wav")
    private let micTestURL = Dictation.workDirectory.appendingPathComponent("mic-test.wav")
    private var micTestPeak: Float = 0
    /// `refine` started when recording started, waiting for the transcript on stdin.
    private var prestartedRefine: ScriptRun?
    /// Apple's speech engine, live: `transcribe-stream`, fed the recording while you speak (nil with Whisper).
    private var speechStream: ScriptRun?
    /// Where the text goes, fixed when recording starts.
    private var startContext: DictationContext?
    private var startTarget: PasteTarget?
    private var recordingStartedAt: Date?
    /// On-screen context for this dictation (opt-in), read just after the key press, and which read it belongs to.
    private var screenContext: ScreenContext.Snapshot?
    private var screenContextRead: UUID?

    init(scriptURL: URL) {
        self.scriptURL = scriptURL
        // Key and result files a crash left behind (each normally lives for one run).
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: Self.workDirectory.path)) ?? []
        for name in leftovers where name.hasPrefix("key-") || name.hasPrefix("result-") {
            try? FileManager.default.removeItem(at: Self.workDirectory.appendingPathComponent(name))
        }
        recorder.onLevel = { [weak self] level in
            guard let self else { return }
            if self.state == .testingMic { self.micTestPeak = max(self.micTestPeak, level) }
            self.onLevel?(level)
        }
    }

    func toggle() {
        switch state {
        case .idle: start()
        case .starting: cancel()
        case .recording: stop()
        case .transcribing, .polishing, .testingMic: break // busy; the overlay already shows progress
        }
    }

    func start(_ job: Job = .dictation) {
        guard state == .idle else { return }
        let target = PasteTarget.capture()
        guard !target.isSecure else {
            return finish(.refused("Not in password fields"))
        }
        begin(job, target: target, context: contextProvider?(target) ?? DictationContext.current(override: nil))
        prestart()
        readScreenContext(target)
        recorder.start(to: recordingURL, deviceUID: settings.inputDeviceUID, onReady: { [weak self] in
            guard let self, self.state == .starting else { return }
            self.state = .recording
            self.recordingStartedAt = Date()
            self.maxDurationTimer = Timer.scheduledTimer(withTimeInterval: self.maxDuration, repeats: false) { [weak self] _ in
                self?.stop()
            }
        }, onFailure: { [weak self] error in
            guard let self else { return }
            switch self.state {
            case .recording:
                // The mic dropped out mid-dictation: transcribe what was captured so far.
                self.stop()
            case .starting:
                self.maxDurationTimer?.invalidate()
                self.dropPrestart()
                self.finish(.failed(error.localizedDescription))
            default:
                break
            }
        })
    }

    /// A dictation or command begins: where its text goes and in which mode are fixed here.
    private func begin(_ job: Job, target: PasteTarget, context: DictationContext) {
        self.job = job
        commandPlan = nil
        commandRefusal = nil
        startTarget = target
        startContext = context
        screenContext = nil
        screenContextRead = nil
        state = .starting
    }

    /// The dictation's cleanup will get on-screen context: the setting applies, and this mode is cleaned up.
    private var wantsScreenContext: Bool {
        job == .dictation && settings.usesScreenContext && startContext?.mode != .raw
    }

    /// Reads the text around the cursor off the main thread (an app that is busy can take a moment to answer) and
    /// hands it to the waiting `refine`. A dictation that has ended or been replaced by then ignores it.
    private func readScreenContext(_ target: PasteTarget) {
        guard wantsScreenContext else { return }
        let read = UUID()
        screenContextRead = read
        let excluded = Set(settings.screenContextExcluded.keys)
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let snapshot = ScreenContext.read(target: target, excluded: excluded)
            DispatchQueue.main.async {
                guard let self, self.screenContextRead == read else { return }
                self.screenContext = snapshot
                // Its size only, never what it says.
                AppLog.write("CONTEXT chars=\(snapshot?.characters ?? 0) ms=\(Self.milliseconds(since: started)) "
                    + "app=\"\(target.appName)\"")
                self.writeScreenContext(to: self.prestartedRefine)
            }
        }
    }

    /// Writes the context where this `refine` reads it (`VTT_CONTEXT_FILE`, 0600, deleted with the run).
    private func writeScreenContext(to run: ScriptRun?) {
        guard let url = run?.contextURL, let data = screenContext?.payload else { return }
        FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    /// The pipeline self-test's way in (`--pipeline-selftest`): a recording that already exists goes through everything
    /// a dictation or a command does after the key press, except the microphone and loading the speech server.
    func process(recording wav: URL, job: Job = .dictation, context: DictationContext, target: PasteTarget,
                 plan: CommandPlan? = nil, screen: ScreenContext.Snapshot? = nil) {
        guard state == .idle else { return }
        begin(job, target: target, context: context)
        commandPlan = plan
        prestart(speech: false)
        // What reading the screen would have found (the test has no window to read).
        if wantsScreenContext {
            screenContext = screen
            writeScreenContext(to: prestartedRefine)
        }
        recorded(wav, speechSeconds: 0)
    }

    /// Records for `duration` seconds without transcribing and reports the peak input level (0...1).
    func testMicrophone(duration: TimeInterval, onReady: @escaping () -> Void,
                        completion: @escaping (Swift.Result<Float, Error>) -> Void) {
        guard state == .idle else { return }
        micTestPeak = 0
        state = .testingMic
        recorder.start(to: micTestURL, deviceUID: settings.inputDeviceUID, onReady: { [weak self] in
            onReady()
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                guard let self, self.state == .testingMic else { return }
                self.recorder.cancel()
                self.state = .idle
                completion(.success(self.micTestPeak))
            }
        }, onFailure: { [weak self] error in
            self?.recorder.cancel()
            self?.state = .idle
            completion(.failure(error))
        })
    }

    func stop() {
        guard state == .recording else { return }
        maxDurationTimer?.invalidate()
        guard let wav = recorder.stop() else {
            dropPrestart()
            finish(.failed("Recording failed"))
            return
        }
        recorded(wav, speechSeconds: recordingStartedAt.map { Date().timeIntervalSince($0) } ?? 0)
    }

    /// The recording is finished: transcribes it, then cleans the text up (or runs the command).
    private func recorded(_ wav: URL, speechSeconds: Double) {
        let context = startContext ?? DictationContext.current(override: nil)
        let target = startTarget ?? PasteTarget.capture()
        var timing = Timing(stoppedAt: Date())
        timing.speechSeconds = speechSeconds
        state = .transcribing
        recorder.onPCM = nil
        if let stream = speechStream {
            // Apple's engine has heard everything already: closing its input finalizes the text (about 0.1 s).
            speechStream = nil
            timing.speechEngine = "apple"
            stream.finish(input: nil, timeout: 30) { [weak self] status, output, _ in
                guard let self else { return }
                if status == 0 {
                    return self.transcribed(status: status, output: output, wav: wav, context: context, target: target,
                                            timing: timing)
                }
                AppLog.write("APPLE speech failed (exit \(status)), using Whisper")
                timing.speechEngine = "whisper"
                self.transcribeFile(wav, engine: "whisper", context: context, target: target, timing: timing)
            }
        } else {
            timing.speechEngine = settings.speechEngine == "apple" ? "file" : "whisper"
            transcribeFile(wav, engine: settings.speechEngine, context: context, target: target, timing: timing)
        }
    }

    /// `dictate.sh transcribe <wav>`, with the given speech engine (Apple's falls back to Whisper in the script).
    private func transcribeFile(_ wav: URL, engine: String, context: DictationContext, target: PasteTarget,
                                timing: Timing) {
        run(["transcribe", wav.path], extraEnv: ["VTT_SPEECH_ENGINE": engine], timeout: 120) { [weak self] status, output, _ in
            self?.transcribed(status: status, output: output, wav: wav, context: context, target: target, timing: timing)
        }
    }

    /// The transcript is in (empty = no speech): runs the cleanup, or the command.
    private func transcribed(status: Int32, output: String, wav: URL, context: DictationContext, target: PasteTarget,
                             timing startTiming: Timing) {
        var timing = startTiming
        try? FileManager.default.removeItem(at: wav)
        timing.transcribeMs = Self.milliseconds(since: timing.stoppedAt)
        var raw = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard status == 0 else { dropPrestart(); return finish(.failed("Transcription failed")) }
        guard !raw.isEmpty else { dropPrestart(); return finish(.noSpeech) }
        if job == .command { return runCommand(instruction: raw, context: context, timing: timing) }

        // "Send it" at the end, in a chat app: those words aren't part of the message.
        var pressReturn = false
        if context.mode == .chat, settings.sendIt, let message = SendIt.strip(raw) {
            pressReturn = true
            raw = message
            if raw.isEmpty {
                dropPrestart()
                return finish(.text(Result(text: "", raw: "", cleanupFailed: false, offlineFallback: false,
                                           details: CleanupDetails(), context: context, target: target, timing: timing,
                                           pressReturn: true)))
            }
        }

        // Always run `refine`: with cleanup off or in Raw mode it skips the model but still applies
        // the dictionary replacements and output filter. The on-device engines (S1-mini, Apple's) skip code mode.
        let usesCleanup = settings.cleanupActive && context.mode != .raw
            && !(settings.usesOnDeviceCleanup && context.mode == .code)
        if usesCleanup { state = .polishing }

        // The `refine` started with recording was started for this context.
        let refineRun: ScriptRun?
        if let prestarted = prestartedRefine {
            prestartedRefine = nil
            refineRun = prestarted
            timing.prestarted = true
        } else {
            refineRun = launch(["refine"], extraEnv: Self.contextEnv(context))
            writeScreenContext(to: refineRun)
        }
        let cleanupStarted = Date()
        guard let refineRun else {
            return finish(.text(Result(text: raw, raw: raw, cleanupFailed: usesCleanup, offlineFallback: false,
                                       details: CleanupDetails(), context: context, target: target, timing: timing,
                                       pressReturn: pressReturn)))
        }
        // A stuck CLI must not hold the dictation: after the script's own limits (Claude 15 s, S1-mini 10 s), stop it
        // and paste Whisper's text.
        refineRun.finish(input: raw, timeout: 45) { [self] status, output, details in
            timing.cleanupMs = Self.milliseconds(since: cleanupStarted)
            let cleaned = output.trimmingCharacters(in: .whitespacesAndNewlines)
            // Exit 4: the online engine was unavailable and an on-device engine cleaned it up. Exit 3: raw text.
            // Exit 5: the meaning guard pasted Whisper's text (the reason is in `details`).
            let offlineFallback = usesCleanup && status == 4 && !cleaned.isEmpty
            let failed = usesCleanup && !offlineFallback && status != 5 && (status != 0 || cleaned.isEmpty)
            finish(.text(Result(text: cleaned.isEmpty ? raw : cleaned, raw: raw, cleanupFailed: failed,
                                offlineFallback: offlineFallback, details: details ?? CleanupDetails(),
                                context: context, target: target, timing: timing, pressReturn: pressReturn)))
        }
    }

    func cancel() {
        guard state == .starting || state == .recording else { return }
        maxDurationTimer?.invalidate()
        recorder.cancel()
        dropPrestart()
        if job == .command, let refusal = commandRefusal { return finish(.refused(refusal)) }
        finish(.cancelled)
    }

    /// Runs `dictate.sh <name> <args>` for a local model server (s1-server, whisper-server): `start --keep` while the
    /// app wants it loaded, `release` to let it stop after idling, `status` (prints running, stopped or missing).
    func server(_ name: String, _ args: [String], completion: ((Int32, String) -> Void)? = nil) {
        run([name] + args) { status, output, _ in completion?(status, output) }
    }

    /// Runs a sample transcript through `refine` like a dictation (Settings → Cleanup → Test). Calls back on main with
    /// the text, which engine produced it and the time taken.
    func testCleanup(_ sample: String, completion: @escaping (_ text: String, _ engine: String, _ seconds: Double) -> Void) {
        let started = Date()
        run(["refine"], input: sample, extraEnv: ["VTT_MODE": "default", "VTT_APP": "OpenVoiceType"],
            timeout: 60) { [weak self] status, output, details in
            guard let self else { return }
            let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
            let problem = details.flatMap { Self.problemDescription($0) }
            let engine: String = switch status {
            case 0 where !self.settings.refine: "No cleanup (turned off)"
            case 0 where !self.settings.cleanupActive: "No cleanup (Claude and the API need Pro; download S1-mini to clean up on this Mac)"
            case 0: Self.engineName(details?.engine ?? "", settings: self.settings)
            case 4: Self.engineName(details?.engine ?? "s1", settings: self.settings)
                + (problem.map { " (\($0))" } ?? " (the online engine was unavailable)")
            case 5: "Whisper's text: the cleanup dropped \(details?.guardReason ?? "something")"
            default: "Raw text" + (problem.map { " (\($0))" } ?? " (cleanup failed; see the log)")
            }
            completion(text.isEmpty ? sample : text, engine, Date().timeIntervalSince(started))
        }
    }

    /// A short name for the engine `refine` reported.
    static func engineName(_ engine: String, settings: AppSettings) -> String {
        switch engine {
        case "claude": "Claude \(settings.claudeModel.capitalized)"
        case "openai": settings.openaiModel.isEmpty ? "the API" : settings.openaiModel
        case "s1": "S1-mini"
        case "apple": "Apple Intelligence"
        default: "no cleanup"
        }
    }

    /// Why the online engine failed, for the overlay and the test result; nil when nothing failed or it was offline.
    /// `engine` is the online engine that ran: the cleanup engine, or Command Mode's.
    static func problemDescription(_ details: CleanupDetails, engine: String = AppSettings.shared.cleanupEngine) -> String? {
        if engine == "apple" {
            switch details.error {
            case "": return nil
            case "config": return AppleEngines.shared.modelProblem ?? "Apple Intelligence isn't available"
            case "timeout": return "Apple Intelligence timed out"
            case "limit": return "Apple Intelligence is busy; try again"
            default: return "Apple Intelligence couldn't clean it up"
            }
        }
        let claude = engine != "openai"
        switch details.error {
        case "limit":
            let resets = details.resets.isEmpty ? "" : ", resets \(details.resets)"
            return (claude ? "Claude limit reached" : "API rate limit") + resets
        case "auth": return claude ? "Claude isn't signed in" : "API key rejected"
        case "auth-mismatch": return "Claude Code changed how scripts sign in; see the log"
        case "config": return "set up the API in Settings"
        case "timeout": return claude ? "Claude timed out" : "the API timed out"
        default: return nil
        }
    }

    /// Runs `dictate.sh <args>` and calls `onLine` on main for each line it prints as it prints it (a download's
    /// progress), then `completion` with the exit status.
    func runLines(_ args: [String], onLine: @escaping (String) -> Void, completion: @escaping (Int32) -> Void) {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path] + args
        process.environment = environment()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return completion(-1) }
        DispatchQueue.global(qos: .utility).async {
            var pending = Data()
            while case let data = output.fileHandleForReading.availableData, !data.isEmpty {
                pending.append(data)
                while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...newline)
                    DispatchQueue.main.async { onLine(line) }
                }
            }
            if !pending.isEmpty {
                let line = String(decoding: pending, as: UTF8.self)
                DispatchQueue.main.async { onLine(line) }
            }
            process.waitUntilExit()
            DispatchQueue.main.async { completion(process.terminationStatus) }
        }
    }

    /// Unloads whisper-server, so the next dictation loads the newly chosen model.
    func reloadWhisperModel() {
        server("whisper-server", ["stop"])
    }

    /// Loads a server once so the bundled build compiles its Metal shaders now (10–20 s the very first time, then
    /// cached by macOS) instead of during the first dictation. It then stops after idling as usual.
    func warmUp(_ name: String) {
        server(name, ["start"]) { [weak self] _, _ in self?.server(name, ["release"]) }
    }

    /// Before the app quits: ends a waiting `refine` and stops both servers (blocks briefly).
    func shutDown() {
        prestartedRefine?.terminate()
        prestartedRefine = nil
        for name in ["s1-server", "whisper-server"] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [scriptURL.path, name, "stop"]
            process.environment = environment()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }
    }

    /// Command Mode, after the instruction is transcribed: writes the plan to the waiting `command`'s file, sends it the
    /// instruction, and reports the new text (or why there's none).
    private func runCommand(instruction: String, context: DictationContext, timing startTiming: Timing) {
        var timing = startTiming
        if let refusal = commandRefusal {
            dropPrestart()
            return finish(.refused(refusal))
        }
        guard let plan = commandPlan else {
            dropPrestart()
            return finish(.failed("Couldn't read the selection"))
        }
        let run = prestartedRefine ?? launch(["command"], extraEnv: Self.contextEnv(context))
        prestartedRefine = nil
        timing.prestarted = run != nil
        guard let run, let file = run.commandURL,
              let data = try? JSONSerialization.data(withJSONObject: plan.payload),
              FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            run?.terminate()
            return finish(.failed("Command Mode couldn't start"))
        }
        state = .polishing
        let started = Date()
        // Claude has 30 s for a command (a long selection takes a while), and a stream the script can't read gets one
        // more try as a one-shot call, so the watchdog allows both.
        run.finish(input: instruction, timeout: 75) { status, output, details in
            timing.cleanupMs = Self.milliseconds(since: started)
            let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
            self.finish(.command(CommandResult(text: text, instruction: instruction, failed: status != 0 || text.isEmpty,
                                               details: details ?? CleanupDetails(), plan: plan, context: context,
                                               timing: timing)))
        }
    }

    /// Starts the slow parts while you speak: loads whisper-server (or starts Apple's engine, fed the recording live), and
    /// launches `refine` (or `command`), which starts Claude and then waits for the transcript. It uses the context fixed
    /// when recording started. `speech` false leaves the speech engine alone (the self-test has its recording already).
    private func prestart(speech: Bool = true) {
        dropPrestart()
        if !speech {
            // Nothing to load.
        } else if settings.speechEngine == "apple", AppleEngines.shared.speechReady,
                  let stream = launch(["transcribe-stream"]) {
            speechStream = stream
            recorder.onPCM = { [weak stream] data in stream?.append(data) }
        } else {
            server("whisper-server", ["start"])
        }
        guard let context = startContext else { return }
        if job == .command {
            prestartedRefine = launch(["command"], extraEnv: Self.contextEnv(context))
            return
        }
        guard settings.cleanupActive, context.mode != .raw,
              let run = launch(["refine"], extraEnv: Self.contextEnv(context)) else { return }
        prestartedRefine = run
    }

    /// Ends a waiting `refine` without a transcript: the script sees empty input and exits, and so does its Claude.
    /// Stops Apple's live engine too, without its text.
    private func dropPrestart() {
        prestartedRefine?.finish(input: nil)
        prestartedRefine = nil
        recorder.onPCM = nil
        speechStream?.terminate()
        speechStream = nil
    }

    private func finish(_ outcome: Outcome) {
        screenContext = nil
        screenContextRead = nil
        state = .idle
        onFinish?(outcome)
    }

    private static func contextEnv(_ context: DictationContext) -> [String: String] {
        ["VTT_MODE": context.mode.rawValue, "VTT_APP": context.appName]
    }

    private static func milliseconds(since date: Date) -> Int { Int(Date().timeIntervalSince(date) * 1000) }

    private func environment(_ extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment.merging(extra) { _, new in new }
        env["VTT_QUIET"] = "on"
        let cleanup = settings.effectiveCleanupEngine
        env["VTT_REFINE"] = settings.cleanupActive ? "on" : "off"
        env["VTT_CLAUDE_MODEL"] = settings.claudeModel
        env["VTT_CLEANUP"] = cleanup == "none" ? settings.cleanupEngine : cleanup
        env["VTT_S1_FALLBACK"] = settings.s1Fallback ? "on" : "off"
        env["VTT_LOG_TEXT"] = settings.logText ? "on" : "off"
        env["VTT_OPENAI_BASE_URL"] = settings.openaiBaseURL.trimmingCharacters(in: .whitespaces)
        env["VTT_OPENAI_MODEL"] = settings.openaiModel.trimmingCharacters(in: .whitespaces)
        env["VTT_COMMAND_ENGINE"] = settings.commandEngine
        env["VTT_SPEECH_ENGINE"] = settings.speechEngine
        if let testEnvironment { return env.merging(testEnvironment) { _, new in new } }
        if let helpers = BundledHelpers.directory { env["VTT_BIN_DIR"] = helpers.path }
        if let model = ModelCatalog.whisperModel(named: settings.whisperModel), model.isInstalled {
            env["VTT_WHISPER_MODEL"] = model.path.path
        }
        // The Claude CLI found through the login shell (npm and nvm installs aren't on the app's PATH); an npm
        // install is a node script that needs its `node` from the same directory.
        if let claude = ClaudeCLI.shared.path {
            env["VTT_CLAUDE_BIN"] = claude
            env["PATH"] = (claude as NSString).deletingLastPathComponent + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        }
        return env
    }

    /// Launches the script now; its stdin stays open until `finish(input:)`. A `refine` gets a private result file, and,
    /// with the API engine, a private file holding the key for this one run; both are deleted when it exits.
    private func launch(_ args: [String], extraEnv: [String: String] = [:]) -> ScriptRun? {
        var env = extraEnv
        var files: [URL] = []
        var resultURL: URL?
        var commandURL: URL?
        var contextURL: URL?
        if args.first == "refine" || args.first == "command" {
            try? FileManager.default.createDirectory(at: Self.workDirectory, withIntermediateDirectories: true)
            let result = Self.workDirectory.appendingPathComponent("result-\(UUID().uuidString).json")
            env["VTT_RESULT_FILE"] = result.path
            files.append(result)
            resultURL = result
            if args.first == "command" {
                // Written when the instruction is ready (the selection is read just after the key press).
                let command = Self.workDirectory.appendingPathComponent("result-command-\(UUID().uuidString).json")
                env["VTT_COMMAND_FILE"] = command.path
                files.append(command)
                commandURL = command
            }
            if args.first == "refine", wantsScreenContext {
                // Written once the screen has been read (just after the key press); the script reads it when the
                // transcript arrives. The name starts with "result-" so a crash's leftover is swept at launch.
                let context = Self.workDirectory.appendingPathComponent("result-context-\(UUID().uuidString).json")
                env["VTT_CONTEXT_FILE"] = context.path
                files.append(context)
                contextURL = context
            }
            let engine = args.first == "command" ? settings.commandEngine : settings.effectiveCleanupEngine
            if engine == "openai", let key = APIKeychain.key(for: settings.openaiBaseURL),
               let keyFile = Self.privateFile(named: "key-\(UUID().uuidString)", contents: key) {
                env["VTT_OPENAI_KEY_FILE"] = keyFile.path
                files.append(keyFile)
            }
        }
        let run = ScriptRun(scriptPath: scriptURL.path, args: args, environment: environment(env), files: files,
                            resultURL: resultURL, commandURL: commandURL, contextURL: contextURL)
        if run == nil { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        return run
    }

    /// A file only this user can read (0600), in the app's temporary directory.
    private static func privateFile(named name: String, contents: String) -> URL? {
        let url = workDirectory.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: url.path, contents: Data(contents.utf8),
                                             attributes: [.posixPermissions: 0o600]) else { return nil }
        return url
    }

    /// Runs the script with `input` on stdin; calls back on main with exit status, stdout and (for `refine`) its details.
    private func run(_ args: [String], input: String? = nil, extraEnv: [String: String] = [:], timeout: TimeInterval? = nil,
                     completion: @escaping (Int32, String, CleanupDetails?) -> Void) {
        guard let run = launch(args, extraEnv: extraEnv) else { return completion(-1, "", nil) }
        run.finish(input: input, timeout: timeout, completion: completion)
    }
}

/// One `dictate.sh` process whose stdin is written later, so it can start work (Claude) before its input exists.
final class ScriptRun {
    private let process = Process()
    private let stdin = Pipe()
    private let stdout = Pipe()
    private var finished = false
    /// `append` writes in order on this queue; `finish` waits for it before closing stdin.
    private let writer = DispatchQueue(label: "ScriptRun.stdin")
    /// Deleted when the process exits (the result file, a key file).
    private let files: [URL]
    private let resultURL: URL?
    /// `command` only: where its JSON goes (`VTT_COMMAND_FILE`).
    let commandURL: URL?
    /// `refine` with on-screen context: where its JSON goes (`VTT_CONTEXT_FILE`).
    let contextURL: URL?

    init?(scriptPath: String, args: [String], environment: [String: String], files: [URL] = [], resultURL: URL? = nil,
          commandURL: URL? = nil, contextURL: URL? = nil) {
        self.files = files
        self.resultURL = resultURL
        self.commandURL = commandURL
        self.contextURL = contextURL
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptPath] + args
        process.environment = environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
    }

    /// Writes `input` (nil writes nothing), closes stdin, and calls back on main with the exit status, stdout and the
    /// details `refine` wrote. With `timeout`, a run still going after that many seconds is terminated (its output is
    /// then empty, and the caller falls back).
    func finish(input: String?, timeout: TimeInterval? = nil,
                completion: ((Int32, String, Dictation.CleanupDetails?) -> Void)? = nil) {
        guard !finished else { return }
        finished = true
        let (process, stdin, stdout, files, resultURL) = (self.process, self.stdin, self.stdout, self.files, self.resultURL)
        if let timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard process.isRunning else { return }
                AppLog.write("SCRIPT \(process.arguments?.dropFirst().first ?? "?") still running after \(Int(timeout)) s, stopped")
                process.terminate()
            }
        }
        let writer = self.writer
        DispatchQueue.global(qos: .userInitiated).async {
            writer.sync {} // whatever `append` queued goes first
            // `write(contentsOf:)` throws instead of raising an uncatchable exception if the script already exited.
            if let input { try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
            try? stdin.fileHandleForWriting.close()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = String(decoding: data, as: UTF8.self)
            let details = resultURL.flatMap { try? Data(contentsOf: $0) }
                .flatMap { try? JSONDecoder().decode(Dictation.CleanupDetails.self, from: $0) }
            files.forEach { try? FileManager.default.removeItem(at: $0) }
            DispatchQueue.main.async { completion?(process.terminationStatus, output, details) }
        }
    }

    /// Writes to stdin now, before `finish` (Apple's engine gets the recording while you speak). Never blocks the caller.
    func append(_ data: Data) {
        guard !finished else { return }
        writer.async { [stdin] in try? stdin.fileHandleForWriting.write(contentsOf: data) }
    }

    func terminate() {
        finished = true
        // Closing stdin too: a helper the script started reads it to the end, and would otherwise wait forever.
        writer.async { [stdin] in try? stdin.fileHandleForWriting.close() }
        if process.isRunning { process.terminate() }
        files.forEach { try? FileManager.default.removeItem(at: $0) }
    }
}
