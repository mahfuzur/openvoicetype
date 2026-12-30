import AppKit
import Carbon

/// `VoiceToText --logic-selftest <report>`: checks the parts of pasting and cleanup that work without sending keystrokes
/// or recording (key codes for the current layout, reading the paste target, the Keychain, refine's result file and the
/// swap logic). One `OK` or `FAIL` line per check. Pasting itself needs a person: see the manual test list in the plan.
enum LogicSelfTest {
    static func run() -> [String] {
        var lines: [String] = []
        func check(_ name: String, _ passed: Bool, _ detail: String = "") {
            lines.append("\(passed ? "OK  " : "FAIL") \(name)\(detail.isEmpty ? "" : ": \(detail)")")
        }

        // The key that types "v" and "z" with ⌘ in the current layout (9 and 6 in QWERTY).
        let v = KeyboardLayout.keyCode(for: "v")
        let z = KeyboardLayout.keyCode(for: "z")
        check("layout key for v", v != nil, v.map { "\($0)" } ?? "not found, falls back to \(kVK_ANSI_V)")
        check("layout key for z", z != nil, z.map { "\($0)" } ?? "not found, falls back to \(kVK_ANSI_Z)")

        // Capturing the frontmost app works with or without Accessibility, and a capture matches itself.
        let target = PasteTarget.capture()
        check("paste target", target.pid != 0, "app=\(target.appName) window=\(target.window != nil) "
            + "title=\(target.windowTitle != nil) secure=\(target.isSecure) accessibility=\(AXIsProcessTrusted())")
        check("paste target unchanged", target.check() == .same)
        check("title normalization", PasteTarget.normalized("(3) Inbox - Gmail") == PasteTarget.normalized("Inbox (12) - Gmail")
            && PasteTarget.normalized("#general - Slack") != PasteTarget.normalized("#random - Slack")
            && PasteTarget.normalized("⠋ claude") == PasteTarget.normalized("✳ claude")
            && PasteTarget.normalized("Notes — Edited") == "Notes" && PasteTarget.normalized("#general") == "#general")

        // Keychain: save, read back and remove a key for a host nobody uses.
        let host = "https://vtt-logic-selftest.invalid/v1"
        let saved = APIKeychain.setKey("sk-selftest-\(UUID().uuidString.prefix(8))", for: host)
        let read = APIKeychain.key(for: host)
        APIKeychain.setKey("", for: host)
        check("keychain round trip", saved && read?.hasPrefix("sk-selftest-") == true && APIKeychain.key(for: host) == nil)
        check("keychain account", APIKeychain.account("http://localhost:11434/v1") == "localhost:11434"
            && APIKeychain.account("https://api.openai.com/v1") == "api.openai.com")

        // refine's result file.
        let json = #"{"engine":"openai","error":"limit","guard":"a number (12)","rejected":"We have users.","resets":"3:45 PM","status":"guard-raw"}"#
        let details = try? JSONDecoder().decode(Dictation.CleanupDetails.self, from: Data(json.utf8))
        check("result file", details?.guardReason == "a number (12)" && details?.rejected == "We have users."
            && details?.resets == "3:45 PM" && details?.engine == "openai")

        // Swap: cleaned → Whisper's text → cleaned; nothing to swap without a cleanup.
        let history = DictationHistory()
        history.add(.init(date: Date(), appName: "Test", mode: .default, raw: "um we have 12 users", cleaned: "We have 12 users.",
                          guardReason: nil, target: target, wasPasted: true, showingRaw: false))
        let first = history.last?.alternative
        history.swappedLast(pasted: true)
        let second = history.last?.alternative
        history.add(.init(date: Date(), appName: "Test", mode: .default, raw: "hello", cleaned: nil, guardReason: nil, target: target,
                          wasPasted: true, showingRaw: true))
        check("swap alternatives", first == "um we have 12 users" && second == "We have 12 users."
            && history.last?.alternative == nil)
        for _ in 0..<12 {
            history.add(.init(date: Date(), appName: "", mode: .default, raw: "x", cleaned: nil, guardReason: nil, target: target,
                              wasPasted: false, showingRaw: true))
        }
        check("history keeps 10", history.entries.count == 10)

        // Command Mode: the line-copy guard and the planner's decisions.
        check("line-copy guard", SelectionReader.looksLikeLineCopy("foo()\n", bundleID: "com.microsoft.VSCode")
            && !SelectionReader.looksLikeLineCopy("foo\nbar\n", bundleID: "com.microsoft.VSCode")
            && !SelectionReader.looksLikeLineCopy("foo()\n", bundleID: "com.apple.TextEdit"))
        func decide(_ text: String?, editable: Bool = true, knowsFocus: Bool = true, session: CommandSession? = nil)
            -> CommandPlanner.Decision {
            CommandPlanner.decide(selection: Selection(text: text, source: .ax, editable: editable, knowsFocus: knowsFocus),
                                  target: target, session: session, lastDictation: nil, reselect: { _ in nil })
        }
        func planned(_ decision: CommandPlanner.Decision) -> CommandPlan? {
            if case .plan(let plan) = decision { return plan }
            return nil
        }
        check("command: edit a selection", planned(decide("hello world"))?.target == .selection
            && planned(decide("hello world"))?.chip == "2 words selected")
        check("command: read-only text is copy only", planned(decide("hello world", editable: false))?.target == .copy)
        if case .refuse = decide(String(repeating: "x", count: CommandPlanner.maxCharacters + 1)) {
            check("command: too long is refused", true)
        } else {
            check("command: too long is refused", false)
        }
        var unreadable = Selection(text: nil, source: .copy, editable: true, knowsFocus: false)
        unreadable.inconclusive = true
        if case .plan(let plan) = CommandPlanner.decide(selection: unreadable, target: target, session: nil, lastDictation: nil,
                                                        reselect: { _ in nil }) {
            check("command: an unreadable selection is copy only", plan.target == .copy)
        } else {
            check("command: an unreadable selection is copy only", false)
        }
        check("command: no selection writes", planned(decide(nil, knowsFocus: false))?.target == .write
            && planned(decide(nil, editable: false))?.target == .copy)
        let session = CommandSession(target: target, original: "hey can u send it", startedAs: .selection)
        session.instructions = ["make it formal"]
        session.current = "Could you please send it?"
        let followUp = planned(decide("Could you  please send it?", session: session))
        let payload = followUp?.payload
        check("command: a follow-up continues the session", followUp?.isFollowUp == true && followUp?.session === session
            && payload?["original"] as? String == "hey can u send it"
            && payload?["current"] as? String == "Could you please send it?"
            && (payload?["turns"] as? [[String: String]])?.first?["instruction"] == "make it formal")
        licenseChecks { name, passed, detail in check(name, passed, detail) }
        snippetChecks { name, passed, detail in check(name, passed, detail) }
        screenContextChecks { name, passed, detail in check(name, passed, detail) }
        smartTextChecks { name, passed, detail in check(name, passed, detail) }
        overlayChecks { name, passed, detail in check(name, passed, detail) }
        modeStyleChecks { name, passed, detail in check(name, passed, detail) }
        historyChecks(target: target) { name, passed, detail in check(name, passed, detail) }
        return lines
    }

    /// A licence service that answers from a script, so the state machine is checked without a network.
    private final class ScriptedLicenseAPI: LicenseAPI {
        var activation: Result<LicenseActivation, LicenseError> = .failure(.notFound)
        var validation: Result<Void, LicenseError> = .success(())
        var deactivation: Result<Void, LicenseError> = .success(())
        var validations = 0
        func activate(key: String, label: String, completion: @escaping (Result<LicenseActivation, LicenseError>) -> Void) {
            completion(activation)
        }
        func validate(key: String, activationID: String, completion: @escaping (Result<Void, LicenseError>) -> Void) {
            validations += 1
            completion(validation)
        }
        func deactivate(key: String, activationID: String, completion: @escaping (Result<Void, LicenseError>) -> Void) {
            completion(deactivation)
        }
    }

    /// History: nothing on disk unless the user keeps it; then a 0600 file, limited by age, read back as copy-only.
    private static func historyChecks(target: PasteTarget, _ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ passed: Bool, _ detail: String = "") { report(name, passed, detail) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("history-selftest-\(UUID().uuidString)")
        let file = root.appendingPathComponent("history.json")
        defer { try? FileManager.default.removeItem(at: root) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        func entry(_ raw: String, _ cleaned: String?, app: String = "Notes") -> DictationHistory.Entry {
            .init(date: clock, appName: app, mode: .chat, raw: raw, cleaned: cleaned, guardReason: nil, target: target,
                  wasPasted: true, showingRaw: cleaned == nil)
        }
        let exists = { FileManager.default.fileExists(atPath: file.path) }

        let session = DictationHistory(url: file, retention: .session, now: { clock })
        session.add(entry("um hello there", "Hello there."))
        check("history: nothing on disk by default", !exists() && session.entries.count == 1)

        session.setRetention(.week)
        let mode = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions] as? Int
        check("history: kept in a file only you can read", exists() && mode == 0o600, "mode=\(String(mode ?? 0, radix: 8))")
        clock += 3 * 86_400
        session.add(entry("second one", nil, app: "Mail"))
        session.swappedLast(pasted: false)

        let reopened = DictationHistory(url: file, retention: .week, now: { clock })
        check("history: read back with both versions", reopened.entries.count == 2 && reopened.entries.last?.cleaned == "Hello there."
            && reopened.entries.last?.raw == "um hello there" && reopened.entries.last?.mode == .chat
            && reopened.entries.first?.appName == "Mail")
        check("history: an entry from the file can't be swapped", reopened.last == nil && reopened.entries.first?.wasPasted == false
            && session.last != nil)

        clock += 5 * 86_400 // the first is now 8 days old, the second 5
        let later = DictationHistory(url: file, retention: .week, now: { clock })
        check("history: older than the chosen time is dropped", later.entries.map(\.raw) == ["second one"])
        let day = DictationHistory(url: file, retention: .day, now: { clock })
        check("history: a shorter time empties the file", day.entries.isEmpty && !exists())

        later.add(entry("third one", "Third one."))
        later.remove(later.entries[0].id)
        check("history: removing one rewrites the file",
              DictationHistory(url: file, retention: .forever, now: { clock }).entries.map(\.raw) == ["second one"])
        later.setRetention(.session)
        check("history: back to memory only deletes the file", !exists() && later.entries.count == 1)
        later.setRetention(.forever)
        later.clear()
        check("history: clearing deletes the file", !exists() && later.entries.isEmpty)
        try? Data("not json".utf8).write(to: file)
        check("history: a file left behind is removed when keeping is off",
              DictationHistory(url: file, retention: .session, now: { clock }).entries.isEmpty && !exists())

        let memory = DictationHistory()
        clock = Date(timeIntervalSince1970: 1_800_000_000)
        memory.add(entry("alpha beta", "Alpha beta.", app: "Slack"))
        clock += 86_400
        memory.add(entry("gamma", nil))
        memory.add(entry("delta", nil))
        let all = HistoryPane.groups(of: memory.entries, matching: "")
        let found = HistoryPane.groups(of: memory.entries, matching: " ALPHA ")
        check("history: grouped by day, newest first, and searchable", all.map(\.entries.count) == [2, 1]
            && all.first?.entries.first?.raw == "delta" && found.count == 1 && found.first?.entries.first?.raw == "alpha beta"
            && HistoryPane.groups(of: memory.entries, matching: "slack").count == 1
            && HistoryPane.groups(of: memory.entries, matching: "zeta").isEmpty)
    }

    /// A mode's own style: saved to a file the script reads, and back to the built-in when emptied or unchanged.
    private static func modeStyleChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ passed: Bool, _ detail: String = "") { report(name, passed, detail) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mode-styles-selftest-\(UUID().uuidString)")
        let builtIn = root.appendingPathComponent("built-in")
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: builtIn, withIntermediateDirectories: true)
        try? "Style: chat message.\n".write(to: builtIn.appendingPathComponent("chat.md"), atomically: true, encoding: .utf8)
        let styles = ModeStyles(directory: root.appendingPathComponent("mine"), builtInDirectory: builtIn)
        check("mode style: built-in until you write one", styles.custom(.chat) == nil && styles.current(.chat) == "Style: chat message.")
        let saved = styles.save("  Short and warm.\n", for: .chat)
        let onDisk = try? String(contentsOf: root.appendingPathComponent("mine/chat.md"), encoding: .utf8)
        check("mode style: yours is saved where the script reads it", saved && onDisk == "Short and warm.\n"
            && styles.current(.chat) == "Short and warm." && styles.custom(.email) == nil)
        styles.save(String(repeating: "x", count: 2_500), for: .chat)
        check("mode style: capped", styles.custom(.chat)?.count == ModeStyles.maxCharacters)
        styles.save("Style: chat message.", for: .chat)
        let backToBuiltIn = styles.custom(.chat) == nil
        styles.save("Mine", for: .chat)
        styles.save("   ", for: .chat)
        check("mode style: unchanged or empty text goes back to the built-in", backToBuiltIn && styles.custom(.chat) == nil
            && !FileManager.default.fileExists(atPath: root.appendingPathComponent("mine/chat.md").path))
        check("mode style: every mode with a cleanup has a built-in one",
              ModeStyles.modes.allSatisfy { !ModeStyles.shared.builtIn($0).isEmpty } && !ModeStyles.modes.contains(.raw))
    }

    /// The small additions: the mode for a web app, the space in front of a paste, and "send it".
    private static func smartTextChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ passed: Bool, _ detail: String = "") { report(name, passed, detail) }
        let chrome = "com.google.Chrome"
        let titles: [(String, DictationMode)] = [
            ("Inbox (3) - me@example.com - Gmail - Google Chrome", .email), ("Mail - Jane Doe - Outlook", .email),
            ("Inbox | me@proton.me | Proton Mail", .email), ("general (Channel) - Acme - Slack", .chat),
            ("(2) Discord | #general | Acme", .chat), ("\u{2022} Discord | @jane", .chat), ("(3) WhatsApp", .chat),
            ("Chat | Jane Doe | Microsoft Teams", .chat), ("Q3 plan - Google Docs", .notes),
            ("Roadmap - Engineering - Confluence", .notes),
            ("How we use Slack at Acme - Blog", .default), ("Slack-like tools compared", .default), ("GitHub", .default),
        ]
        let wrong = titles.filter { DictationMode.forApp(bundleID: chrome, windowTitle: $0.0) != $0.1 }.map(\.0)
        check("mode from a website's title", wrong.isEmpty, wrong.joined(separator: "; "))
        check("website modes: only in browsers, and after the user's own choice",
              DictationMode.forApp(bundleID: "com.apple.TextEdit", windowTitle: "Notes - Gmail") == .notes
              && DictationMode.forApp(bundleID: chrome, custom: [chrome: .code], windowTitle: "x - Gmail") == .code
              && DictationMode.forApp(bundleID: chrome, windowTitle: nil) == .default)

        let spacing: [(String?, String, String)] = [
            ("Hello.", "How are you", " "), ("word", "next", " "), ("done,", "and", " "), ("(see)", "above", " "),
            ("costs 5", "$20", " "), ("Hello. ", "How", ""), ("line\n", "Next", ""), ("(", "note", ""), ("\u{201C}", "Quote", ""),
            ("say \"", "hi", ""), ("word", ", then", ""), ("word", ".", ""), (nil, "Text", ""), ("", "Text", ""), ("word", "", ""),
            ("user@", "example", ""), ("path/", "file", ""), ("\u{65E5}\u{672C}", "\u{8A9E}", ""), ("abc", "\u{65E5}", ""),
        ]
        let bad = spacing.filter { SmartSpacing.prefix(before: $0.0, text: $0.1) != $0.2 }.map { "[\($0.0 ?? "nil")]+[\($0.1)]" }
        check("smart spacing", bad.isEmpty, bad.joined(separator: " "))

        check("send it: a sentence of its own at the end", SendIt.strip("See you at 5. Send it.") == "See you at 5."
            && SendIt.strip("Are you coming? send it") == "Are you coming?" && SendIt.strip("Send it.") == ""
            && SendIt.strip(" send it! ") == "" && SendIt.strip("Line one.\nLine two. Send it") == "Line one.\nLine two.")
        check("send it: not inside a sentence", SendIt.strip("I'll have Bob send it.") == nil
            && SendIt.strip("See you at 5, send it") == nil && SendIt.strip("Send it now.") == nil
            && SendIt.strip("Please resend it.") == nil && SendIt.strip("See you at 5.") == nil)
    }

    /// The overlay while it's hidden: the still `.idle` phase. SwiftUI keeps animating a panel nobody sees, so any other
    /// phase left there costs CPU all day. Nothing here is put on the screen.
    private static func overlayChecks(_ report: (String, Bool, String) -> Void) {
        let overlay = OverlayController()
        report("overlay: idle until it is shown", OverlayModel().phase == .idle && overlay.model.phase == .idle,
               "\(overlay.model.phase)")
        // "Show the overlay while recording" switched off: a dictation never changes the phase.
        overlay.isEnabled = false
        overlay.showRecording()
        overlay.show(.transcribing)
        overlay.finish(.success("Pasted"), after: 0)
        report("overlay: idle while it is switched off", overlay.model.phase == .idle, "\(overlay.model.phase)")
        // Faded out: idle again, whatever it showed. The phase is set directly, because `show` would draw the pill.
        overlay.model.phase = .recording
        overlay.hide()
        let deadline = Date().addingTimeInterval(3)
        while overlay.model.phase != .idle, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        report("overlay: idle once it has faded out", overlay.model.phase == .idle, "\(overlay.model.phase)")
    }

    /// On-screen context: what is cut from around the cursor, which apps are never read, and what the script is given.
    private static func screenContextChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ passed: Bool, _ detail: String = "") { report(name, passed, detail) }
        let text = String(repeating: "a", count: 2_000) + "CURSOR" + String(repeating: "b", count: 700)
        let cut = ScreenContext.slices(of: text, selection: NSRange(location: 2_000, length: 6))
        check("screen context is capped around the cursor", cut.before == String(repeating: "a", count: 1_500)
            && cut.after == String(repeating: "b", count: 500), "\(cut.before.count) before, \(cut.after.count) after")
        let short = ScreenContext.slices(of: "Hi Siobhan, ", selection: NSRange(location: 12, length: 0))
        check("screen context at the end of a short text", short.before == "Hi Siobhan, " && short.after == "")
        // A cut that would land inside an emoji drops the emoji instead of leaving half of it.
        let emoji = String(repeating: "x", count: 1_499) + "😀" + "|" + "😀" + String(repeating: "y", count: 498) + "😀z"
        let cursor = (String(repeating: "x", count: 1_499) + "😀" + "|") as NSString
        let split = ScreenContext.slices(of: "😀" + emoji, selection: NSRange(location: 2 + cursor.length, length: 0))
        check("screen context never cuts a character in half", !split.before.unicodeScalars.contains("\u{FFFD}")
            && !split.after.unicodeScalars.contains("\u{FFFD}") && split.before.hasSuffix("😀|") && split.after.hasPrefix("😀y")
            && (split.before as NSString).length <= 1_500 && (split.after as NSString).length <= 500,
            "\((split.before as NSString).length) before, \((split.after as NSString).length) after")
        check("screen context with a selection out of range", ScreenContext.slices(of: "abc", selection: NSRange(location: 9, length: 0)) == ("", ""))
        check("apps never read for context", ScreenContext.isExcluded("com.1password.1password", custom: [])
            && ScreenContext.isExcluded("com.agilebits.onepassword7", custom: [])
            && ScreenContext.isExcluded("in.sinew.Enpass-Desktop.App", custom: [])
            && ScreenContext.isExcluded("com.apple.Passwords", custom: [])
            && ScreenContext.isExcluded("com.apple.Terminal", custom: []) && ScreenContext.isExcluded(nil, custom: [])
            && ScreenContext.isExcluded("com.example.Bank", custom: ["com.example.bank"])
            && !ScreenContext.isExcluded("com.apple.mail", custom: ["com.example.bank"]))
        let snapshot = ScreenContext.Snapshot(title: "Inbox", before: "Hi \"S\"\n", after: "")
        let json = snapshot.payload.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: String]
        check("screen context file", json == ["title": "Inbox", "before": "Hi \"S\"\n", "after": ""]
            && !snapshot.isEmpty && ScreenContext.Snapshot(title: " ", before: "\n", after: "").isEmpty && snapshot.characters == 12)
    }

    /// The snippets file: what the editor accepts, how triggers are compared, and a round trip through a temporary file.
    private static func snippetChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ passed: Bool, _ detail: String = "") { report(name, passed, detail) }
        check("snippet trigger comparison", SnippetsFile.normalized("  My  Address. ") == "my address"
            && SnippetsFile.normalized("What\u{2019}s up?") == "what's up" && SnippetsFile.normalized("E-mail") == "e mail"
            && SnippetsFile.normalized("…!") == "")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snippets-selftest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = SnippetsFile(url: url)
        check("no snippets file until one is added", !FileManager.default.fileExists(atPath: url.path))
        file.snippets.append(.init(trigger: "my address", text: "221B Baker Street\nLondon"))
        check("snippet rules", file.problem(trigger: "My Address!", text: "x") != nil
            && file.problem(trigger: "My Address!", text: "x", editing: file.snippets[0].id) == nil
            && file.problem(trigger: "...", text: "x") != nil && file.problem(trigger: "sig", text: " \n") != nil
            && file.problem(trigger: String(repeating: "a", count: 61), text: "x") != nil
            && file.problem(trigger: "sig", text: String(repeating: "a", count: 4_001)) != nil
            && file.problem(trigger: "sig", text: "Best,\nS") == nil)
        let mode = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
        let again = SnippetsFile(url: url)
        check("snippets file round trip", again.snippets.map(\.trigger) == ["my address"]
            && again.snippets.first?.text == "221B Baker Street\nLondon" && mode == 0o600, "mode \(String(mode ?? 0, radix: 8))")
        // A file edited by hand: the entries that are fine still load.
        try? Data(#"[{"trigger": "ok", "text": "fine"}, {"trigger": 3}, "junk"]"#.utf8).write(to: url)
        again.load()
        check("snippets file with a broken entry", again.snippets.map(\.trigger) == ["ok"])
    }

    private static func licenseChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ passed: Bool) { report(name, passed, "") }
        let store = LicenseConfig(organizationID: "org", storeURL: URL(string: "https://example.com/buy")!, portalURL: nil,
                                  apiBase: URL(string: "https://example.invalid")!, price: "$29.99")
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let day = 86_400.0

        check("license: no store is a community build",
              LicenseManager(config: nil, store: MemoryLicenseStore()).state == .community
              && LicenseManager(config: nil, store: MemoryLicenseStore()).isUnlocked(.commandMode))
        // Earlier users: the store names the day "before the paid release" ends.
        var dated = store
        dated.earlyCutoff = LicenseConfig.day("2027-02-01")
        let cutoff = dated.earlyCutoff ?? .distantPast
        func firstState(_ config: LicenseConfig, earlierUse: Date?) -> LicenseState {
            LicenseManager(config: config, store: MemoryLicenseStore(), earlierUse: earlierUse, now: { clock }).state
        }
        check("license: the cut-off is a day in UTC", cutoff.timeIntervalSince1970 == 1_801_440_000
            && LicenseConfig.day("2027-2-1") == nil && LicenseConfig.day("2027-13-01") == nil && LicenseConfig.day("soon") == nil)
        check("license: a day the month doesn't have isn't a cut-off",
              LicenseConfig.day("2027-02-30") == nil && LicenseConfig.day("2027-02-29") == nil
              && LicenseConfig.day("2027-04-31") == nil && LicenseConfig.day("2027-00-10") == nil
              && LicenseConfig.day("2028-02-29") != nil && LicenseConfig.day("2027-12-31") != nil)
        check("license: an install from before the cut-off keeps everything",
              firstState(dated, earlierUse: cutoff - day) == .earlyAdopter
              && firstState(dated, earlierUse: .distantPast) == .earlyAdopter)
        check("license: an old version installed after the cut-off gets the trial",
              firstState(dated, earlierUse: cutoff) == .trial(daysLeft: LicenseConfig.trialDays)
              && firstState(dated, earlierUse: cutoff + 30 * day) == .trial(daysLeft: LicenseConfig.trialDays))
        check("license: a new install is never an earlier one",
              firstState(dated, earlierUse: nil) == .trial(daysLeft: LicenseConfig.trialDays)
              && firstState(store, earlierUse: nil) == .trial(daysLeft: LicenseConfig.trialDays))
        check("license: without a cut-off every earlier install counts", firstState(store, earlierUse: clock) == .earlyAdopter)
        let earlyStore = MemoryLicenseStore()
        _ = LicenseManager(config: dated, store: earlyStore, earlierUse: cutoff - day, now: { clock })
        check("license: it's decided once, at the first launch",
              LicenseManager(config: dated, store: earlyStore, earlierUse: nil, now: { clock + 400 * day }).state == .earlyAdopter)
        let folders = FileManager.default.temporaryDirectory.appendingPathComponent("license-selftest-\(UUID().uuidString)")
        let older = folders.appendingPathComponent("older")
        let newer = folders.appendingPathComponent("newer")
        for folder in [older, newer] { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try? FileManager.default.setAttributes([.creationDate: cutoff - 90 * day], ofItemAtPath: older.path)
        let dates = InstallEvidence.firstUse(in: [newer, folders.appendingPathComponent("missing"), older])
        check("license: the first use is the oldest folder's date",
              dates.map { abs($0.timeIntervalSince(cutoff - 90 * day)) < 2 } == true
              && InstallEvidence.firstUse(in: [folders.appendingPathComponent("missing")]) == nil)
        // Who ran it before: saved settings, or a Whisper model when setup never saved them (a CLI install, "Later").
        let none = [folders.appendingPathComponent("missing")]
        check("license: a Mac with settings or a model ran it before, a bare one didn't",
              InstallEvidence.earlierUse(settingsSaved: false, modelInstalled: false, in: [older]) == nil
              && InstallEvidence.earlierUse(settingsSaved: true, modelInstalled: false, in: [older]) == dates
              && InstallEvidence.earlierUse(settingsSaved: false, modelInstalled: true, in: [older]) == dates
              && InstallEvidence.earlierUse(settingsSaved: false, modelInstalled: true, in: none) == .distantPast)
        let whisper = folders.appendingPathComponent("models/whisper")
        try? FileManager.default.createDirectory(at: whisper, withIntermediateDirectories: true)
        let emptyFolder = InstallEvidence.hasWhisperModel(in: whisper)
        try? Data().write(to: whisper.appendingPathComponent("ggml-large-v3-turbo-q5_0.bin.part"))
        let partOnly = InstallEvidence.hasWhisperModel(in: whisper)
        try? Data().write(to: whisper.appendingPathComponent("ggml-large-v3-turbo-q5_0.bin"))
        check("license: a finished Whisper model counts, a download in progress doesn't",
              !emptyFolder && !partOnly && InstallEvidence.hasWhisperModel(in: whisper)
              && !InstallEvidence.hasWhisperModel(in: folders.appendingPathComponent("missing"))
              && InstallEvidence.whisperDirectory.standardizedFileURL == ModelCatalog.whisperDirectory.standardizedFileURL)
        try? FileManager.default.removeItem(at: folders)

        let memory = MemoryLicenseStore()
        let api = ScriptedLicenseAPI()
        let manager = LicenseManager(config: store, store: memory, api: api, now: { clock })
        check("license: a new install starts the trial", manager.state == .trial(daysLeft: LicenseConfig.trialDays)
            && manager.isUnlocked(.aiCleanup))
        clock += 13.5 * day
        manager.refresh()
        check("license: the trial's last day", manager.state == .trial(daysLeft: 1))
        clock -= 60 * day
        manager.refresh()
        check("license: a clock set back doesn't lengthen the trial", manager.state == .trial(daysLeft: LicenseConfig.trialDays))
        clock += 60 * day + day
        manager.refresh()
        check("license: after the trial the Pro features lock", manager.state == .free
            && ProFeature.allCases.count == 3 && ProFeature.allCases.allSatisfy { !manager.isUnlocked($0) })
        check("license: a relaunch doesn't restart the trial",
              LicenseManager(config: store, store: memory, api: api, earlierUse: .distantPast, now: { clock }).state == .free)

        manager.activate("  WRONG-KEY ")
        check("license: a wrong key changes nothing", manager.state == .free && manager.notice?.isError == true)
        api.activation = .failure(.refused("License key activation limit already reached"))
        manager.activate("OVT-KEY")
        check("license: a key at its device limit says so", manager.state == .free
            && manager.notice?.text.contains("device limit") == true)
        api.activation = .failure(.unavailable("offline"))
        manager.activate("OVT-KEY")
        check("license: an unreachable service changes nothing", manager.state == .free && manager.notice?.isError == true)
        api.activation = .success(LicenseActivation(id: "act-1", displayKey: "****-KEY1"))
        manager.activate("OVT-KEY")
        check("license: a good key activates", manager.state == .licensed(displayKey: "****-KEY1")
            && manager.isUnlocked(.commandMode) && memory.string("key") == "OVT-KEY" && memory.string("activation") == "act-1")

        manager.revalidateIfDue()
        check("license: not checked again within a week", api.validations == 0)
        clock += 8 * day
        api.validation = .failure(.unavailable("offline"))
        manager.revalidateIfDue()
        check("license: offline never removes a licence", api.validations == 1 && manager.state == .licensed(displayKey: "****-KEY1"))
        api.validation = .failure(.notFound)
        manager.revalidateIfDue()
        check("license: a refunded key is removed", manager.state == .free && memory.string("key") == nil)

        api.activation = .success(LicenseActivation(id: "act-2", displayKey: "****-KEY1"))
        manager.activate("OVT-KEY")
        api.deactivation = .failure(.unavailable("offline"))
        manager.deactivate()
        check("license: removing the key works offline too", manager.state == .free && memory.string("activation") == nil
            && manager.notice?.isError == true)

        // Usage counts: numbers only, by day.
        var today = Date(timeIntervalSince1970: 1_800_000_000)
        let stats = UsageStats(url: nil, days: [:], now: { today })
        stats.record(text: "one two three four", speechSeconds: 2)
        stats.record(text: "   ", speechSeconds: 5)
        today += day
        stats.record(text: "five six", speechSeconds: 1)
        check("stats: words, dictations and the streak", stats.totalWords == 6 && stats.totalDictations == 2 && stats.streak == 2
            && stats.activeDays == 2 && stats.longestStreak == 2)
        let weeks = stats.weeks(3)
        let shown = weeks.flatMap { $0 }.compactMap { $0 }
        check("stats: the activity calendar ends today", weeks.count == 3 && weeks.allSatisfy { $0.count == 7 }
            && shown.last?.isToday == true && shown.last?.words == 2 && shown.dropLast().last?.words == 4
            && shown.map(\.words).reduce(0, +) == 6 && shown.filter(\.isToday).count == 1)
        today += 2 * day
        check("stats: a missed day ends the streak", stats.streak == 0 && stats.longestStreak == 2)
        stats.record(text: "seven", speechSeconds: 1)
        check("stats: the longest streak outlives a gap", stats.streak == 1 && stats.longestStreak == 2 && stats.activeDays == 3)
        check("stats: time saved", abs(stats.minutesSaved - (7.0 / 40 - 4.0 / 60)) < 0.0001
            && UsageStats.duration(minutes: 200) == "3 h 20 min")
    }
}
