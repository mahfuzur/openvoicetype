import AppKit
import AVFoundation
import Carbon
import Combine
import ObjCSupport

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var menuBarIcon: MenuBarIcon!
    private var dictation: Dictation!
    private var hotKey: HotKey?
    private var swapKey: HotKey?
    private var commandKey: HotKey?
    /// The current Command Mode edit, for follow-ups and Restore Original (in memory only).
    private var commandSession: CommandSession?
    private var escapeKey: HotKey?
    private var lastResult: String?
    private let history = DictationHistory.forApp()
    private let overlay = OverlayController()
    private var connectingWork: DispatchWorkItem?

    private let settings = AppSettings.shared
    private let claude = ClaudeCLI.shared
    private let models = ModelManager.shared
    private let updater = Updater.shared
    private let license = LicenseManager.shared
    private let stats = UsageStats.shared
    private var subscriptions: Set<AnyCancellable> = []
    private lazy var setupWindow = SetupWindowController(actions: actions, lastResult: lastResultModel)
    private lazy var mainWindow = MainWindowController(actions: actions, history: history)
    private let lastResultModel = LastResult()
    private var updateTimer: Timer?

    /// From `dictate.sh s1-server status`; nil until the first check finishes.
    private var s1Installed: Bool?
    private var hotKeyLabel: String { settings.hotKey.label }
    /// When the hotkey went down in hold-to-talk mode.
    private var holdStartedAt: Date?
    /// Which key is being held in hold-to-talk mode.
    private var holdJob: Dictation.Job = .dictation
    /// Set when a hold-to-talk press was too short, so the overlay explains instead of saying "Cancelled".
    private var showHoldHint = false

    private var actions: AppActions {
        AppActions(
            testMicrophone: { [weak self] in self?.testMicrophone() },
            testCleanup: { [weak self] sample, completion in self?.dictation.testCleanup(sample, completion: completion) },
            openSetup: { [weak self] in self?.setupWindow.show() },
            openSettings: { [weak self] in self?.mainWindow.show(.general) })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let script = Bundle.main.url(forResource: "dictate", withExtension: "sh") else {
            fatalAlert("dictate.sh is missing from the app bundle. Rebuild with scripts/build-app.sh.")
            return
        }
        dictation = Dictation(scriptURL: script)
        dictation.onStateChange = { [weak self] state in self?.stateChanged(state) }
        dictation.onLevel = { [weak self] level in self?.overlay.push(level: level) }
        dictation.onFinish = { [weak self] outcome in self?.finished(outcome) }
        dictation.contextProvider = { [weak self] target in
            DictationContext.current(override: self?.settings.modeOverride, custom: self?.settings.appModes ?? [:],
                                     windowTitle: target.windowTitle)
        }
        overlay.isEnabled = settings.showOverlay
        overlay.position = settings.overlayPosition

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        menuBarIcon = MenuBarIcon(button: statusItem.button!)

        if let index = CommandLine.arguments.firstIndex(of: "--overlay-snapshots"),
           index + 1 < CommandLine.arguments.count {
            let directory = URL(fileURLWithPath: CommandLine.arguments[index + 1])
            Task { @MainActor in
                OverlaySnapshots.render(to: directory)
                NSApp.terminate(nil)
            }
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--settings-snapshots"),
           index + 1 < CommandLine.arguments.count {
            claude.refresh()
            SettingsSnapshots.render(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]), actions: actions,
                                     lastResult: lastResultModel) { NSApp.terminate(nil) }
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--recorder-selftest"),
           index + 1 < CommandLine.arguments.count {
            let pinDefault = CommandLine.arguments.contains("--pin-default")
            runRecorderSelfTest(report: URL(fileURLWithPath: CommandLine.arguments[index + 1]),
                                deviceUID: pinDefault ? AudioDevices.defaultInput()?.uid : settings.inputDeviceUID)
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--logic-selftest"), index + 1 < CommandLine.arguments.count {
            // For development: checks the parts of pasting that need no keystrokes, and writes one line per check.
            let report = URL(fileURLWithPath: CommandLine.arguments[index + 1])
            try? LogicSelfTest.run().joined(separator: "\n").appending("\n").write(to: report, atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--pipeline-selftest"), index + 1 < CommandLine.arguments.count {
            // For development and CI (scripts/test-app.sh): recordings go through the real pipeline with stand-ins
            // for Claude and the speech engine; one line per check.
            PipelineSelfTest.run(dictation: dictation, report: URL(fileURLWithPath: CommandLine.arguments[index + 1])) {
                NSApp.terminate(nil)
            }
            return
        }
        if CommandLine.arguments.contains("--settings-window-test") {
            // For development: opens the real window on its General settings, prints the window's size once it has
            // settled, and quits.
            mainWindow.show(.general)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let size = self.mainWindow.window?.frame.size ?? .zero
                print("main window \(Int(size.width))x\(Int(size.height)) section=general")
                NSApp.terminate(nil)
            }
            return
        }
        if CommandLine.arguments.contains("--overlay-demo") {
            runOverlayDemo()
            return
        }
        NSApp.mainMenu = Self.editMenu()
        // Before the hotkey: a running old "Voice to Text" would own it until it's quit.
        Migration.offerToRemoveOldApp()
        registerHotKey()
        observeSettings()
        claude.refresh()
        models.onInstalled = { [weak self] model in self?.modelInstalled(model) }
        AppleEngines.shared.runner = { [weak self] args, onLine, completion in
            guard let self else { return completion(-1) }
            self.dictation.runLines(args, onLine: onLine, completion: completion)
        }
        AppleEngines.shared.refresh()
        refreshS1Status()
        updateS1Server()
        warmUpNewHelpers()
        updater.checkIfDue()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            self?.updater.checkIfDue()
            self?.license.refresh() // a trial counts down while the app stays open
            self?.license.revalidateIfDue()
        }
        license.revalidateIfDue()
        license.$state.dropFirst().removeDuplicates().sink { [weak self] state in
            // Pro locking or unlocking changes which cleanup engine runs, so S1-mini may need loading or releasing.
            DispatchQueue.main.async {
                self?.updateS1Server()
                self?.announceTrialEnd(state)
            }
        }.store(in: &subscriptions)
        announceTrialEnd(license.state)
        if settings.setupCompleted && !AppLocation.needsMove {
            requestMicrophoneIfNeeded()
            if !AXIsProcessTrusted() { Permissions.promptAccessibility() }
        } else {
            setupWindow.show()
        }
    }

    /// The first time the trial is found to be over, the main window says so, once: what still works and how to buy.
    /// Nothing is ever added to the dictated text, and no dictation is blocked.
    private func announceTrialEnd(_ state: LicenseState) {
        guard state == .free, !UserDefaults.standard.bool(forKey: "trialEndShown") else { return }
        UserDefaults.standard.set(true, forKey: "trialEndShown")
        AppLog.write("LICENSE trial ended")
        mainWindow.show(.license)
    }

    /// An accessory app has no menu bar, but its windows still take ⌘X, ⌘C, ⌘V, ⌘A, ⌘Z and ⌘W from the main menu:
    /// without one, a licence or API key couldn't be pasted with the keyboard.
    private static func editMenu() -> NSMenu {
        let main = NSMenu()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        main.addItem(editItem)
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        let windowItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        windowItem.submenu = window
        main.addItem(windowItem)
        return main
    }

    /// Applies setting changes made anywhere (menu, Settings, setup).
    private func observeSettings() {
        settings.$hotKey.dropFirst().removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.registerHotKey() }
        }.store(in: &subscriptions)
        Publishers.CombineLatest(settings.$swapHotKey, settings.$commandHotKey).dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.registerHotKey() }
        }.store(in: &subscriptions)
        settings.$isRecordingHotKey.dropFirst().removeDuplicates().sink { [weak self] recording in
            // The recorder needs the key events: a registered hotkey would swallow its own combo.
            if recording {
                self?.hotKey = nil
                self?.swapKey = nil
                self?.commandKey = nil
            } else {
                DispatchQueue.main.async { self?.registerHotKey() }
            }
        }.store(in: &subscriptions)
        settings.$showOverlay.dropFirst().sink { [weak self] in self?.overlay.isEnabled = $0 }.store(in: &subscriptions)
        settings.$overlayPosition.dropFirst().removeDuplicates().sink { [weak self] position in
            self?.overlay.position = position
            self?.overlay.finish(.message("Overlay position", isError: false), after: 1.2) // preview where it appears
        }.store(in: &subscriptions)
        Publishers.CombineLatest(settings.$refine, settings.$cleanupEngine).dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateS1Server() }
        }.store(in: &subscriptions)
        settings.$whisperModel.dropFirst().removeDuplicates().sink { [weak self] _ in
            self?.dictation.reloadWhisperModel()
        }.store(in: &subscriptions)
    }

    /// After an install or an update, the helpers compile their Metal shaders on first launch (10–20 s; macOS caches the
    /// result per binary and location). Do it now, in the background, instead of during the first dictation.
    private func warmUpNewHelpers() {
        guard let helper = BundledHelpers.directory?.appendingPathComponent("whisper-server"),
              let attributes = try? FileManager.default.attributesOfItem(atPath: helper.path),
              let modified = attributes[.modificationDate] as? Date else { return }
        let stamp = "\(Updater.currentVersion)-\(Int(modified.timeIntervalSince1970))-\(helper.path)"
        guard UserDefaults.standard.string(forKey: "warmedHelpers") != stamp else { return }
        UserDefaults.standard.set(stamp, forKey: "warmedHelpers")
        if ModelCatalog.whisperModel(named: settings.whisperModel)?.isInstalled == true {
            dictation.warmUp("whisper-server")
        }
        if ModelCatalog.s1Mini.isInstalled && !settings.usesS1 { dictation.warmUp("s1-server") }
    }

    /// A download finished: load it once now, so the bundled build's first-launch shader compile doesn't slow
    /// down the first dictation.
    private func modelInstalled(_ model: ModelFile) {
        // A new user who downloaded a different model than the selected one (from its own row) should get it.
        if model.directory == ModelCatalog.whisperDirectory,
           ModelCatalog.whisperModel(named: settings.whisperModel)?.isInstalled != true {
            settings.whisperModel = model.fileName
        }
        if model == ModelCatalog.s1Mini {
            refreshS1Status()
            if settings.usesS1 { updateS1Server() } else { dictation.warmUp("s1-server") }
        } else if model.fileName == settings.whisperModel {
            dictation.warmUp("whisper-server")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        dictation?.shutDown()
    }

    // MARK: - S1-mini server

    private func refreshS1Status() {
        dictation.server("s1-server", ["status"]) { [weak self] _, output in
            self?.s1Installed = output.trimmingCharacters(in: .whitespacesAndNewlines) != "missing"
                && ModelCatalog.s1Mini.isInstalled
        }
    }

    /// Keeps S1-mini loaded while it's the selected cleanup; otherwise lets it stop after idling
    /// (a Claude fallback starts it on demand).
    private func updateS1Server() {
        dictation.server("s1-server", settings.usesS1 ? ["start", "--keep"] : ["release"])
    }

    /// Records 2 s from the selected mic and writes a one-line report (for development: checks that
    /// the recorder delivers audio and writes a valid WAV). Launch with `open` so the app's own
    /// microphone permission applies.
    private func runRecorderSelfTest(report: URL, deviceUID: String?) {
        let recorder = Recorder()
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("voice-to-text/selftest-rec.wav")
        let started = Date()
        var peak: Float = 0
        var readyAfter: TimeInterval = -1
        recorder.onLevel = { peak = max(peak, $0) }
        func write(_ line: String) {
            try? (line + "\n").write(to: report, atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
        // Confirms Objective-C exceptions are converted into Swift errors instead of crashing.
        var catcher = "not-caught"
        do {
            try VTTObjC.catchException { _ = NSArray().object(at: 1) }
        } catch {
            catcher = "ok"
        }
        recorder.start(to: wav, deviceUID: deviceUID, onReady: {
            readyAfter = Date().timeIntervalSince(started)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let url = recorder.stop() else { return write("FAIL stop returned nil") }
                let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                write(String(format: "OK device=%@ ready=%.2fs peak=%.2f wavBytes=%d exceptionCatcher=%@",
                             recorder.deviceName, readyAfter, peak, bytes, catcher))
            }
        }, onFailure: { error in
            write("FAIL \(error.localizedDescription)")
        })
    }

    /// Cycles the overlay through every state with synthetic levels (for development and screenshots).
    private func runOverlayDemo() {
        overlay.isEnabled = true
        overlay.showRecording()
        menuBarIcon.setActive(true)
        var tick = 0.0
        let levels = Timer.scheduledTimer(withTimeInterval: 1.0 / 45, repeats: true) { [weak self] _ in
            tick += 1
            let speech = abs(sin(tick / 9)) * (0.55 + 0.45 * abs(sin(tick / 2.3)))
            self?.overlay.push(level: Float(speech))
        }
        let steps: [(TimeInterval, () -> Void)] = [
            (4.0, { levels.invalidate(); self.overlay.show(.transcribing) }),
            (6.0, { self.overlay.show(.polishing(offline: false)) }),
            (8.5, { self.overlay.finish(.success("Pasted"), after: 1.5); self.menuBarIcon.setActive(false) }),
            (10.5, { self.overlay.finish(.message("No speech detected", isError: false), after: 1.5) }),
            (12.5, { self.overlay.finish(.message("Transcription failed", isError: true), after: 1.5) }),
            (14.5, { NSApp.terminate(nil) }),
        ]
        for (delay, action) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
        }
    }

    // MARK: - Dictation flow

    private func stateChanged(_ state: Dictation.State) {
        updateIcon(state)
        let wantsEscape = state == .starting || state == .recording
        if wantsEscape != (escapeKey != nil) {
            escapeKey = nil // unregister before registering again: the same combo can't be held twice
            if wantsEscape { escapeKey = HotKey(HotKey.escape) { [weak self] in self?.dictation.cancel() } }
        }

        connectingWork?.cancel()
        switch state {
        case .starting:
            // Built-in mics start in ~50 ms; only show "Connecting" for slow (Bluetooth) ones.
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.dictation.state == .starting else { return }
                self.overlay.show(.connecting(self.dictation.deviceName))
            }
            connectingWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        case .recording:
            play("Tink")
            // Command Mode shows what it will act on; the selection is usually read by now.
            overlay.showRecording(chip: dictation.job == .command ? dictation.commandPlan?.chip ?? "Reading the selection…" : nil)
        case .transcribing:
            play("Pop")
            overlay.show(.transcribing)
        case .polishing:
            if dictation.job == .command {
                overlay.show(.editing(dictation.commandPlan?.workingLabel ?? "Editing"))
            } else {
                overlay.show(.polishing(offline: settings.usesOnDeviceCleanup))
            }
        case .idle, .testingMic:
            break
        }
    }

    private func finished(_ outcome: Dictation.Outcome) {
        // A command that ends without a result must not leave our last paste selected (the next keystroke would replace it).
        if dictation.job == .command {
            if case .command = outcome {} else { undoCommandSelection() }
        }
        switch outcome {
        case .text(let result):
            deliver(result)
        case .command(let result):
            deliverCommand(result)
        case .noSpeech:
            AppLog.write("RESULT no-speech")
            play("Funk")
            overlay.finish(.message("No speech detected", isError: false), after: 1.6)
        case .cancelled where showHoldHint:
            showHoldHint = false
            AppLog.write("RESULT cancelled (hold-to-talk tap)")
            overlay.finish(.message("Hold \(hotKeyLabel) while you speak", isError: false), after: 1.4)
        case .cancelled:
            AppLog.write("RESULT cancelled")
            play("Funk")
            overlay.finish(.message("Cancelled", isError: false), after: 0.8)
        case .refused(let message):
            AppLog.write("RESULT refused: \(message)")
            play("Funk")
            overlay.finish(.message(message, isError: false), after: 1.8)
        case .failed(let message):
            AppLog.write("RESULT failed: \(message)")
            play("Basso")
            overlay.finish(.message(message, isError: true), after: 2.5)
        }
    }

    /// Pastes a finished dictation, unless focus moved to another app or window (then it's copied) or a password field
    /// has focus (then it's only kept for Copy Last). Says what happened, including why cleanup didn't run.
    private func deliver(_ result: Dictation.Result) {
        let text = result.text
        let details = result.details
        if text.isEmpty, result.pressReturn { return sendOnly(result) }
        lastResult = text
        let html = richHTML(for: text, mode: result.context.mode)
        let check: PasteTarget.Check = settings.autoPaste ? result.target.check() : .same
        let problem = Dictation.problemDescription(details)
        let guarded = details.status == "guard-raw"
        var pasted = false
        var prefix = ""
        var sent = false
        let label: String
        switch check {
        case .secure:
            label = "Not pasted: a password field has focus (see Copy Last)"
        case .changed(let whereTo):
            Paster.copy(text, html: html)
            label = "Copied: you switched to \(whereTo). Press ⌘V"
        case .same:
            // A space in front when the cursor follows a word or a full stop. Not for a list (it starts its own lines),
            // and not in code, where a space can change what the line means.
            if settings.smartSpacing, settings.autoPaste, html == nil, result.context.mode != .code {
                prefix = SmartSpacing.prefix(before: PasteTarget.textBeforeCursor(count: 2), text: text)
            }
            pasted = Paster.paste(prefix + text, html: html, autoPaste: settings.autoPaste,
                                  then: result.pressReturn ? { Paster.pressReturn() } : nil)
            sent = pasted && result.pressReturn
            let modeSuffix = result.context.mode == .default ? "" : " · \(result.context.mode.title)"
            if !settings.autoPaste {
                label = "Copied" + modeSuffix
            } else if !pasted {
                label = "Copied. Press ⌘V (allow Accessibility to auto-paste)"
            } else if sent {
                label = "Sent"
            } else if guarded {
                label = "Pasted Whisper's text: the cleanup dropped \(details.guardReason)"
            } else if result.offlineFallback {
                label = "Pasted · cleaned offline" + (problem.map { " · \($0)" } ?? "")
            } else if result.cleanupFailed {
                label = "Pasted without cleanup" + (problem.map { " · \($0)" } ?? "")
            } else {
                label = "Pasted" + modeSuffix
            }
        }
        let cleaned: String? = guarded ? (details.rejected.isEmpty ? nil : details.rejected)
            : result.cleanupFailed || details.engine == "none" || details.engine.isEmpty ? nil : text
        history.add(.init(date: Date(), appName: result.context.appName, mode: result.context.mode,
                          raw: details.raw.isEmpty ? result.raw : details.raw, cleaned: cleaned,
                          guardReason: guarded ? details.guardReason : nil, target: result.target,
                          // A message that was sent can't be taken back with ⌘Z: a swap then only copies.
                          wasPasted: pasted && !sent, showingRaw: guarded || cleaned == nil, prefix: prefix))

        stats.record(text: text, speechSeconds: result.timing.speechSeconds)

        let outcome = sent ? "sent" : pasted ? "pasted" : check == .secure ? "withheld-secure" : "copied"
        AppLog.write("RESULT \(outcome) mode=\(result.context.mode.rawValue) app=\"\(result.context.appName)\" "
            + "chars=\(text.count) rich=\(html != nil) status=\(details.status.isEmpty ? "-" : details.status) "
            + "engine=\(details.engine.isEmpty ? "-" : details.engine)"
            + (details.error.isEmpty ? "" : " error=\(details.error)")
            + (guarded ? " guard=\"\(settings.logText ? details.guardReason : details.guardReason.components(separatedBy: " (")[0])\"" : "")
            + " target=\(checkLabel(check)) cleanupFailed=\(result.cleanupFailed) offlineFallback=\(result.offlineFallback)")
        let timing = result.timing
        let total = Int(Date().timeIntervalSince(timing.stoppedAt) * 1000)
        lastResultModel.summary = "It worked: \(String(format: "%.1f", Double(total) / 1000)) s after you stopped, "
            + "cleaned up with \(Dictation.engineName(details.engine, settings: settings))."
        AppLog.write("TIMING stop→transcript=\(timing.transcribeMs)ms transcript→cleaned=\(timing.cleanupMs)ms "
            + "cleaned→pasted=\(total - timing.transcribeMs - timing.cleanupMs)ms total=\(total)ms "
            + "prestarted=\(timing.prestarted) speech=\(timing.speechEngine) mode=\(result.context.mode.rawValue)")
        if check == .secure { play("Funk") }
        let notice = check != .same || guarded || problem != nil
        overlay.finish(check == .same && pasted && !notice ? .success(label) : .message(label, isError: false),
                       after: pasted && !notice ? 0.9 : 3.0)
    }

    /// "Send it" with nothing else said: Return for what is already typed in the chat app, if it still has focus.
    private func sendOnly(_ result: Dictation.Result) {
        let check: PasteTarget.Check = result.target.check()
        guard check == .same, settings.autoPaste, AXIsProcessTrusted() else {
            AppLog.write("RESULT send-skipped app=\"\(result.context.appName)\" target=\(checkLabel(check))")
            overlay.finish(.message(check == .same ? "Not sent: allow Accessibility to press Return"
                : "Not sent: you switched away", isError: false), after: 2.5)
            return
        }
        Paster.pressReturn()
        history.invalidateLast()
        AppLog.write("RESULT sent-only app=\"\(result.context.appName)\"")
        overlay.finish(.success("Sent"), after: 0.9)
    }

    private func checkLabel(_ check: PasteTarget.Check) -> String {
        switch check {
        case .same: "same"
        case .changed: "changed"
        case .secure: "secure"
        }
    }

    /// Rich text only helps where lists render; terminals and editors get plain text.
    private func richHTML(for text: String, mode: DictationMode) -> String? {
        settings.richPaste && mode != .code && RichText.containsList(text) ? RichText.html(from: text) : nil
    }

    /// ⌃⌥Z: puts the other version of the last dictation in its place, Whisper's text for the cleanup or back. Undoes the
    /// paste (⌘Z) and pastes the other version, if the same app and window are still in front, the paste is still right
    /// before the cursor (checked through Accessibility; where the app doesn't say, only within 30 s), and it's under 2
    /// minutes old. Terminals and editors, where ⌘Z doesn't take a paste back, and every other case get the other version
    /// on the clipboard instead.
    @objc private func swapLastPaste() {
        guard dictation.state == .idle else { return }
        guard let last = history.last, let alternative = last.alternative else {
            overlay.finish(.message(history.last == nil ? "No dictation to swap yet"
                : "Nothing to swap: there's no other version", isError: false), after: 1.8)
            return
        }
        let name = last.showingRaw ? "the cleaned text" : "Whisper's text"
        let age = Date().timeIntervalSince(last.date)
        func squeezed(_ text: String) -> String {
            text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        }
        let stillThere: Bool = {
            let shown = squeezed(last.shown)
            guard let before = PasteTarget.textBeforeCursor(count: last.shown.count + 40) else { return age < 30 }
            return squeezed(before).hasSuffix(String(shown.suffix(200)))
        }()
        guard last.wasPasted, age < 120, settings.autoPaste, AXIsProcessTrusted(), last.mode != .code,
              last.target?.check() == .same, stillThere else {
            Paster.copy(alternative)
            history.swappedLast(pasted: false)
            overlay.finish(.message("Copied \(name). Press ⌘V", isError: false), after: 2.5)
            return
        }
        let html = richHTML(for: alternative, mode: last.mode)
        Paster.whenModifiersReleased {
            Paster.sendShortcut("z", fallback: CGKeyCode(kVK_ANSI_Z))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                Paster.paste((html == nil ? last.prefix : "") + alternative, html: html, autoPaste: true)
            }
        }
        history.swappedLast(pasted: true)
        lastResult = alternative
        AppLog.write("SWAP to \(last.showingRaw ? "cleaned" : "raw") app=\"\(last.appName)\"")
        overlay.finish(.success("Replaced with \(name) · \(settings.swapHotKey.label) swaps back"), after: 1.8)
    }

    private func play(_ sound: String) {
        guard settings.playSounds else { return }
        NSSound(named: NSSound.Name(sound))?.play()
    }

    private func updateIcon(_ state: Dictation.State) {
        menuBarIcon.setActive(state != .idle)
    }

    // MARK: - Hotkey

    private func registerHotKey() {
        hotKey = nil
        swapKey = nil
        guard !settings.isRecordingHotKey else { return }
        hotKey = HotKey(settings.hotKey, onRelease: { [weak self] in self?.hotKeyReleased(.dictation) }) { [weak self] in
            self?.hotKeyPressed()
        }
        settings.hotKeyError = hotKey == nil ? "\(hotKeyLabel) is used by another app. Pick another." : nil
        if hotKey == nil {
            notify("\(hotKeyLabel) is used by another app. Pick a different hotkey in Settings.")
        }
        if settings.swapHotKey != settings.hotKey {
            swapKey = HotKey(settings.swapHotKey) { [weak self] in self?.swapLastPaste() }
        }
        settings.swapHotKeyError = swapKey == nil ? "\(settings.swapHotKey.label) is taken. Pick another." : nil
        commandKey = nil
        if settings.commandHotKey != settings.hotKey && settings.commandHotKey != settings.swapHotKey {
            commandKey = HotKey(settings.commandHotKey, onRelease: { [weak self] in self?.hotKeyReleased(.command) }) { [weak self] in
                self?.hotKeyPressed(.command)
            }
        }
        settings.commandHotKeyError = commandKey == nil ? "\(settings.commandHotKey.label) is taken. Pick another." : nil
    }

    /// No speech model yet (a new Mac before setup finished): open setup instead of failing to transcribe.
    private func speechModelMissing() -> Bool {
        guard dictation.state == .idle,
              !(ModelCatalog.whisperModel(named: settings.whisperModel)?.isInstalled ?? false) else { return false }
        overlay.finish(.message("Download a speech model first", isError: false), after: 2.0)
        setupWindow.show()
        return true
    }

    private func hotKeyPressed(_ job: Dictation.Job = .dictation) {
        guard !speechModelMissing() else { return }
        if !settings.holdToTalk && dictation.state != .idle { return dictation.toggle() } // the second press stops
        guard dictation.state == .idle else { return }
        job == .command ? startCommand() : dictation.start()
        // Hold to talk: only a start that happened waits for its key's release.
        if settings.holdToTalk && dictation.state != .idle {
            holdStartedAt = Date()
            holdJob = job
        }
    }

    // MARK: - Command Mode

    /// Starts recording the instruction, and meanwhile reads the selection and decides what the command acts on
    /// (the overlay's chip says it before you've finished speaking).
    private func startCommand() {
        guard license.isUnlocked(.commandMode) else {
            AppLog.write("COMMAND locked (needs Pro)")
            overlay.finish(.message("Command Mode needs OpenVoiceType Pro (menu → Get Pro)", isError: false), after: 2.8)
            return
        }
        if settings.commandEngine == "openai" && settings.openaiModel.trimmingCharacters(in: .whitespaces).isEmpty {
            overlay.finish(.message("Set up the API for Command Mode in Settings → Cleanup", isError: false), after: 2.5)
            return
        }
        let target = PasteTarget.capture()
        dictation.start(.command)
        guard dictation.job == .command, dictation.state != .idle else { return } // refused (a password field)
        SelectionReader.read(target: target) { [weak self] selection in
            guard let self, self.dictation.job == .command,
                  [.starting, .recording, .transcribing].contains(self.dictation.state) else { return }
            switch CommandPlanner.decide(selection: selection, target: target, session: self.commandSession,
                                         lastDictation: self.history.last, reselect: PasteTarget.selectBeforeCursor) {
            case .refuse(let message):
                self.dictation.commandRefusal = message
            case .plan(let plan):
                self.dictation.commandPlan = plan
                self.overlay.setChip(plan.chip)
                AppLog.write("COMMAND start target=\(plan.target.rawValue) source=\(selection.source.rawValue) "
                    + "selChars=\(plan.text.count) followUp=\(plan.isFollowUp) app=\"\(target.appName)\"")
            }
        }
    }

    /// Puts a command's result where it belongs: over the selection (if it's still selected), at the cursor, or on the
    /// clipboard. Says what happened, including why nothing changed.
    private func deliverCommand(_ result: Dictation.CommandResult) {
        let plan = result.plan
        let session = plan.session
        let details = result.details
        let engine = settings.commandEngine == "openai" ? "the API" : "Claude"
        guard !result.failed else {
            let message: String = switch details.error {
            case "offline": "Command Mode needs \(engine): you're offline. Nothing changed"
            case "auth": settings.commandEngine == "openai" ? "The API key was rejected. Nothing changed"
                : "Command Mode needs Claude: sign in (Settings → Cleanup)"
            case "config": "Set up the API in Settings → Cleanup"
            case "limit", "auth-mismatch", "timeout":
                (Dictation.problemDescription(details, engine: settings.commandEngine) ?? "\(engine) failed") + ". Nothing changed"
            default: "Couldn't edit: nothing was changed"
            }
            AppLog.write("COMMAND failed target=\(plan.target.rawValue) error=\(details.error.isEmpty ? "empty" : details.error) "
                + "ms=\(result.timing.cleanupMs)")
            play("Basso")
            undoCommandSelection(plan)
            overlay.finish(.message(message, isError: true), after: 3.0)
            return
        }
        let text = result.text
        let html = richHTML(for: text, mode: result.context.mode)
        var pasted = false
        let label: String
        let check = settings.autoPaste ? session.target.check() : .same
        switch plan.target {
        case .copy:
            Paster.copy(text)
            label = "Copied · " + Self.preview(text.components(separatedBy: .newlines).first ?? text, 40)
        case .write, .selection, .lastDictation:
            // A replace needs the same text still selected; Accessibility tells in most native apps.
            // Web content often reports "" for the selected-text attribute, so there only the text markers count, and an
            // app that says nothing is trusted.
            let stillSelected = plan.expectedSelection.map { expected in
                PasteTarget.currentSelection(markers: plan.source != .ax)
                    .map { CommandPlanner.squeezed($0) == CommandPlanner.squeezed(expected) } ?? true
            } ?? true
            if check == .secure {
                label = "Not pasted: a password field has focus (see Copy Last)"
            } else if case .changed(let whereTo) = check {
                Paster.copy(text, html: html)
                label = "Copied: you switched to \(whereTo). Press ⌘V"
            } else if !stillSelected {
                Paster.copy(text, html: html)
                label = "Selection changed: result copied. Press ⌘V"
            } else {
                pasted = Paster.paste(text, html: html, autoPaste: settings.autoPaste)
                label = !pasted ? "Copied. Press ⌘V" : plan.target == .write ? "Written · ⌘Z to undo" : "Replaced · ⌘Z to undo"
            }
        }
        if !pasted { undoCommandSelection(plan) }
        // ⌃⌥Z swaps a dictation's last paste; after a command pasted, that paste is no longer the last one.
        if pasted { history.invalidateLast() }
        lastResult = text
        session.instructions.append(result.instruction)
        session.current = text
        session.pastedLast = pasted
        session.lastUsed = Date()
        commandSession = session
        AppLog.write("COMMAND \(pasted ? "pasted" : "copied") target=\(plan.target.rawValue) followUp=\(plan.isFollowUp) "
            + "engine=\(details.engine) chars=\(text.count) check=\(checkLabel(check)) ms=\(result.timing.cleanupMs) "
            + "total=\(Int(Date().timeIntervalSince(result.timing.stoppedAt) * 1000))")
        overlay.finish(pasted ? .success(label) : .message(label, isError: false), after: pasted ? 1.4 : 3.0)
    }

    /// When the command had selected our last paste itself and nothing was pasted: put the cursor back where it was.
    private func undoCommandSelection(_ plan: CommandPlan? = nil) {
        guard let plan = plan ?? dictation.commandPlan, let cursor = plan.restoreCursor else { return }
        PasteTarget.undoSelect(plan.text, cursor: cursor)
    }

    /// Menu → Restore Original Text: puts back the text from before the first edit of the current Command Mode session.
    @objc private func restoreOriginal() {
        guard dictation.state == .idle, let session = commandSession, session.canRestore, let current = session.current else { return }
        let label: String
        if session.pastedLast, settings.autoPaste, session.target.check() == .same, PasteTarget.selectBeforeCursor(current) != nil {
            Paster.paste(session.original, html: nil, autoPaste: true)
            label = "Restored the original text"
        } else {
            Paster.copy(session.original)
            label = "Copied the original text. Press ⌘V"
        }
        AppLog.write("COMMAND restore-original")
        commandSession = nil
        overlay.finish(.success(label), after: 1.8)
    }

    @objc private func startCommandFromMenu() {
        guard dictation.state == .idle else { return }
        hotKeyPressed(.command)
    }

    /// Hold to talk: releasing the hotkey stops and pastes. A press under 0.3 s is treated as an accidental tap.
    private func hotKeyReleased(_ job: Dictation.Job) {
        guard settings.holdToTalk, let started = holdStartedAt, job == holdJob, dictation.job == job else { return }
        holdStartedAt = nil
        if Date().timeIntervalSince(started) < 0.3 {
            showHoldHint = true
            dictation.cancel()
        } else if dictation.state == .recording {
            dictation.stop()
        } else {
            dictation.cancel() // released before the mic was ready: nothing useful was recorded
        }
    }

    // MARK: - Menu

    /// A short menu for quick switches; everything else is in the Settings window.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let hold = settings.holdToTalk

        let status: String = switch dictation.state {
        case .idle: "Ready. \(hold ? "Hold" : "Press") \(hotKeyLabel) to dictate"
        case .starting: "Starting \(dictation.deviceName)…"
        case .recording where dictation.job == .command:
            "Listening for a command… \(hold ? "Release" : "Press") \(settings.commandHotKey.label) to finish, Esc to cancel"
        case .recording: "Recording… \(hold ? "Release" : "Press") \(hotKeyLabel) to finish, Esc to cancel"
        case .testingMic: "Testing \(dictation.deviceName)…"
        case .transcribing: "Transcribing…"
        case .polishing where dictation.job == .command:
            settings.commandEngine == "openai" ? "Editing with the API…" : "Editing with Claude…"
        case .polishing: settings.usesS1 ? "Polishing with S1-mini…" : settings.usesAPI ? "Polishing with the API…"
            : settings.usesApple ? "Polishing with Apple Intelligence…" : "Polishing with Claude…"
        }
        menu.addItem(disabled(status))
        if let release = updater.available {
            menu.addItem(item("Update Available (\(release.version))…", #selector(openUpdate)))
        }
        if !settings.setupCompleted || AppLocation.needsMove {
            menu.addItem(item("Finish Setting Up…", #selector(openSetup)))
        }
        menu.addItem(.separator())

        switch dictation.state {
        case .idle:
            menu.addItem(item("Start Dictation", #selector(toggleDictation)))
            let command = item("Edit Selection by Voice", #selector(startCommandFromMenu))
            command.toolTip = "Command Mode (\(settings.commandHotKey.label)): select text, then say how to change it"
            menu.addItem(command)
        case .starting: menu.addItem(item("Cancel", #selector(cancelDictation)))
        case .testingMic: menu.addItem(disabled("Testing microphone…"))
        case .recording:
            menu.addItem(item("Stop and Paste", #selector(toggleDictation)))
            menu.addItem(item("Cancel Recording", #selector(cancelDictation)))
        case .transcribing, .polishing: menu.addItem(disabled("Working…"))
        }
        if let lastResult {
            menu.addItem(item("Copy Last: \(Self.preview(lastResult, 50))", #selector(copyLast)))
        }
        if let last = history.last, last.alternative != nil {
            let swap = item(last.showingRaw ? "Swap Last Paste to the Cleaned Text" : "Swap Last Paste to Whisper's Text",
                            #selector(swapLastPaste))
            swap.toolTip = "Undoes the last paste and pastes the other version (\(settings.swapHotKey.label))"
            menu.addItem(swap)
        }
        if !history.entries.isEmpty { menu.addItem(historyMenuItem()) }
        if let session = commandSession, session.canRestore, dictation.state == .idle {
            menu.addItem(item("Restore Original Text", #selector(restoreOriginal)))
        }

        menu.addItem(.separator())
        menu.addItem(modeMenuItem())
        menu.addItem(cleanupMenuItem())
        menu.addItem(microphoneMenuItem())

        menu.addItem(.separator())
        license.refresh()
        switch license.state {
        case .trial, .free:
            menu.addItem(item("\(license.state.title) · Get Pro…", #selector(openLicense)))
        case .community, .earlyAdopter, .licensed:
            break
        }
        menu.addItem(item("Open OpenVoiceType", #selector(openMainWindow), key: "o"))
        menu.addItem(item("Settings…", #selector(openSettingsWindow), key: ","))
        menu.addItem(item("Set Up…", #selector(openSetup)))
        menu.addItem(.separator())
        menu.addItem(item("Quit OpenVoiceType", #selector(quit), key: "q"))
    }

    private func cleanupMenuItem() -> NSMenuItem {
        refreshS1Status() // for the next time the menu opens
        let installed = s1Installed ?? ModelCatalog.s1Mini.isInstalled
        let menu = NSMenu()
        menu.addItem(item("Off (paste Whisper's text)", #selector(selectCleanupOff), checked: !settings.refine))
        menu.addItem(.separator())
        for (title, model) in [("Claude Haiku (fastest)", "haiku"), ("Claude Sonnet (smarter)", "sonnet")] {
            let entry = item(title, #selector(selectModel(_:)),
                             checked: settings.refine && settings.cleanupEngine == "claude" && settings.claudeModel == model)
            entry.representedObject = model
            menu.addItem(entry)
        }
        let s1Item = item(installed ? "S1-mini (offline)" : "S1-mini (download in Settings)", #selector(selectS1),
                          checked: settings.refine && settings.cleanupEngine == "s1")
        s1Item.isEnabled = installed
        menu.addItem(s1Item)
        if AppleEngines.isSupported {
            let apple = AppleEngines.shared
            apple.refresh() // for the next time the menu opens
            let appleItem = item(apple.modelAvailable ? "Apple Intelligence (on this Mac)"
                                 : "Apple Intelligence (\(apple.modelProblem ?? "unavailable"))",
                                 #selector(selectApple), checked: settings.refine && settings.cleanupEngine == "apple")
            appleItem.isEnabled = apple.modelAvailable
            menu.addItem(appleItem)
        }
        let apiModel = settings.openaiModel.trimmingCharacters(in: .whitespaces)
        let apiItem = item(apiModel.isEmpty ? "API (set up in Settings)" : "API: \(apiModel)", #selector(selectAPI),
                           checked: settings.refine && settings.cleanupEngine == "openai")
        apiItem.isEnabled = !apiModel.isEmpty
        menu.addItem(apiItem)
        menu.addItem(.separator())
        menu.addItem(item("Cleanup Settings…", #selector(openCleanupSettings)))
        menu.autoenablesItems = false

        let current = !settings.refine ? "Off" : settings.cleanupEngine == "s1" ? "S1-mini"
            : settings.cleanupEngine == "apple" ? "Apple Intelligence"
            : settings.cleanupEngine == "openai" ? "API" : "Claude \(settings.claudeModel.capitalized)"
        return submenu("Clean Up With: \(current)" + (settings.cleanupNeedsPro ? " (needs Pro)" : ""), menu)
    }

    /// Recent Dictations: the last 10, each with Copy Cleaned Text and Copy Whisper's Text.
    private func historyMenuItem() -> NSMenuItem {
        let menu = NSMenu()
        let time = DateFormatter()
        time.timeStyle = .short
        for entry in history.entries.prefix(DictationHistory.sessionLimit) {
            let sub = NSMenu()
            if let cleaned = entry.cleaned {
                let copy = item(entry.guardReason == nil ? "Copy Cleaned Text" : "Copy Cleaned Text (turned down: it dropped \(entry.guardReason!))",
                                #selector(copyText(_:)))
                copy.representedObject = cleaned
                sub.addItem(copy)
            }
            let raw = item("Copy Whisper's Text", #selector(copyText(_:)))
            raw.representedObject = entry.raw
            sub.addItem(raw)
            let shown = entry.showingRaw ? entry.raw : entry.cleaned ?? entry.raw
            let app = entry.appName.isEmpty ? "" : " · \(entry.appName)"
            menu.addItem(submenu("\(time.string(from: entry.date))\(app): \(Self.preview(shown, 40))", sub))
        }
        menu.addItem(.separator())
        if history.entries.count > DictationHistory.sessionLimit {
            menu.addItem(item("All History…", #selector(openHistory)))
        }
        menu.addItem(disabled(history.retention.keepsOnDisk ? "Kept on this Mac (change it in History)"
                              : "Kept in memory only, never saved to disk"))
        return submenu("Recent Dictations", menu)
    }

    private static func preview(_ text: String, _ length: Int) -> String {
        let line = text.replacingOccurrences(of: "\n", with: " ")
        return line.count > length ? String(line.prefix(length)) + "…" : line
    }

    private func modeMenuItem() -> NSMenuItem {
        let menu = NSMenu()
        menu.addItem(item("Auto (by app)", #selector(selectMode(_:)), checked: settings.modeOverride == nil))
        menu.addItem(.separator())
        for mode in DictationMode.allCases {
            let entry = item(mode.title, #selector(selectMode(_:)), checked: settings.modeOverride == mode)
            entry.representedObject = mode.rawValue
            menu.addItem(entry)
        }
        return submenu("Mode: \(settings.modeOverride?.title ?? "Auto")", menu)
    }

    private func microphoneMenuItem() -> NSMenuItem {
        let devices = AudioDevices.inputDevices()
        let systemDefault = AudioDevices.defaultInput()
        let selected = settings.inputDeviceUID.flatMap { uid in devices.first { $0.uid == uid } }
        let menu = NSMenu()

        let defaultTitle = "System Default" + (systemDefault.map { " (\($0.name))" } ?? "")
        menu.addItem(item(defaultTitle, #selector(selectMicrophone(_:)), checked: settings.inputDeviceUID == nil))
        menu.addItem(.separator())
        for device in devices {
            let title = device.name + (device.isBluetooth ? " (Bluetooth)" : "")
            let entry = item(title, #selector(selectMicrophone(_:)), checked: device.uid == settings.inputDeviceUID)
            entry.representedObject = device.uid
            menu.addItem(entry)
        }
        if let uid = settings.inputDeviceUID, selected == nil {
            // The chosen mic isn't connected; recording falls back to the system default.
            let missing = disabled("\(settings.inputDeviceName ?? uid) (not connected)")
            missing.state = .on
            menu.addItem(missing)
        }

        menu.addItem(.separator())
        let testItem = item("Test Microphone…", #selector(testMicrophone))
        testItem.isEnabled = dictation.state == .idle
        menu.addItem(testItem)

        let active = selected ?? systemDefault
        if active?.isBluetooth == true {
            menu.addItem(.separator())
            menu.addItem(disabled("Tip: Bluetooth mics switch earbuds to low-quality"))
            menu.addItem(disabled("call mode. The built-in mic often transcribes better."))
        }

        menu.autoenablesItems = false
        return submenu("Microphone: \(active?.name ?? "None")", menu)
    }

    private func item(_ title: String, _ action: Selector, checked: Bool = false, key: String = "") -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.target = self
        entry.state = checked ? .on : .off
        return entry
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.isEnabled = false
        return entry
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.submenu = menu
        return entry
    }

    // MARK: - Actions

    @objc private func toggleDictation() {
        guard !speechModelMissing() else { return }
        dictation.toggle()
    }
    @objc private func cancelDictation() { dictation.cancel() }
    @objc private func openSettingsWindow() { mainWindow.show(.general) }
    @objc private func openMainWindow() { mainWindow.show() }
    @objc private func openLicense() { mainWindow.show(.license) }
    @objc private func openHistory() { mainWindow.show(.history) }
    @objc private func openCleanupSettings() { mainWindow.show(.cleanup) }
    @objc private func openSetup() { setupWindow.show() }
    @objc private func openUpdate() { updater.openReleasePage() }

    @objc private func selectCleanupOff() { settings.refine = false }

    @objc private func selectModel(_ sender: NSMenuItem) {
        guard let model = sender.representedObject as? String else { return }
        settings.claudeModel = model
        settings.cleanupEngine = "claude"
        settings.refine = true
    }

    @objc private func selectS1() {
        settings.cleanupEngine = "s1"
        settings.refine = true
    }

    @objc private func selectApple() {
        settings.cleanupEngine = "apple"
        settings.refine = true
    }

    @objc private func selectAPI() {
        settings.cleanupEngine = "openai"
        settings.refine = true
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        settings.modeOverride = (sender.representedObject as? String).flatMap(DictationMode.init(rawValue:))
    }

    @objc private func selectMicrophone(_ sender: NSMenuItem) {
        let uid = sender.representedObject as? String
        settings.inputDeviceUID = uid
        settings.inputDeviceName = uid.flatMap(AudioDevices.device(uid:))?.name
    }

    @objc private func testMicrophone() {
        guard dictation.state == .idle else { return }
        overlay.isEnabled = true // always show the test, even if the overlay is turned off
        overlay.show(.connecting(AudioDevices.device(uid: settings.inputDeviceUID ?? "")?.name
            ?? AudioDevices.defaultInput()?.name ?? "microphone"))
        dictation.testMicrophone(duration: 4, onReady: { [weak self] in
            guard let self else { return }
            self.overlay.showMicTest(deviceName: self.dictation.deviceName)
        }, completion: { [weak self] result in
            guard let self else { return }
            let name = self.dictation.deviceName
            switch result {
            case .success(let peak) where peak >= 0.45:
                self.overlay.finish(.success("\(name) works"), after: 2.0)
            case .success(let peak) where peak >= 0.15:
                self.overlay.finish(.message("\(name) is very quiet. Speak up or move closer", isError: false), after: 3.0)
            case .success:
                self.play("Basso")
                self.overlay.finish(.message("No sound from \(name). Check mic or pick another", isError: true), after: 3.5)
            case .failure(let error):
                self.play("Basso")
                self.overlay.finish(.message(error.localizedDescription, isError: true), after: 3.5)
            }
            self.overlay.isEnabled = self.settings.showOverlay
        })
    }

    @objc private func copyLast() {
        guard let lastResult else { return }
        Paster.copy(lastResult)
    }

    @objc private func copyText(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        Paster.copy(text)
    }

    @objc private func quit() {
        dictation.cancel()
        NSApp.terminate(nil)
    }

    // MARK: - Permissions & helpers

    private func requestMicrophoneIfNeeded() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return }
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
    }

    private func notify(_ message: String) {
        let escaped = message.replacingOccurrences(of: "\"", with: "\\\"")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "display notification \"\(escaped)\" with title \"OpenVoiceType\""]
        try? process.run()
    }

    private func fatalAlert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "OpenVoiceType"
        alert.informativeText = message
        alert.runModal()
        NSApp.terminate(nil)
    }
}
