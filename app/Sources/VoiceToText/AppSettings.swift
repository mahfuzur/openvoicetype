import Combine
import Foundation

/// Every user setting, stored in UserDefaults under the keys the menu has always used. The menu, the Settings window,
/// first-run setup and `Dictation` all read this one object, so a change anywhere shows everywhere.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    /// Where the settings are kept. The pipeline self-test changes settings, so it gets a store of its own (emptied
    /// before and after): the real settings are never touched.
    static let store: UserDefaults = {
        guard CommandLine.arguments.contains("--pipeline-selftest"),
              let suite = UserDefaults(suiteName: selfTestSuite) else { return .standard }
        suite.removePersistentDomain(forName: selfTestSuite)
        return suite
    }()
    static let selfTestSuite = "io.github.mahfuzur.openvoicetype.selftest"

    /// Empties the self-test's store and removes its file (an emptied domain otherwise leaves an empty plist behind).
    static func removeSelfTestStore() {
        guard store !== UserDefaults.standard else { return }
        store.removePersistentDomain(forName: selfTestSuite)
        store.synchronize()
        try? FileManager.default.removeItem(at: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(selfTestSuite).plist"))
    }

    private let defaults = AppSettings.store

    @Published var hotKey: HotKey.Combo { didSet { hotKey.save(to: defaults) } }
    /// Hold to talk: hold the hotkey while speaking and release it to finish. Off = press to start and to stop.
    @Published var holdToTalk: Bool { didSet { defaults.set(holdToTalk, forKey: "holdToTalk") } }
    /// True while the Settings window records a new hotkey, so the current one is unregistered meanwhile.
    @Published var isRecordingHotKey = false
    /// Set when the chosen hotkey couldn't be registered (another app owns it).
    @Published var hotKeyError: String?
    /// Swaps the last paste between the cleaned text and Whisper's text (⌃⌥Z by default).
    @Published var swapHotKey: HotKey.Combo { didSet { swapHotKey.save(to: defaults, prefix: "swapHotKey") } }
    @Published var swapHotKeyError: String?
    /// Command Mode: select text, press it, and say how to change it (⌃⌥⇧Space by default).
    @Published var commandHotKey: HotKey.Combo { didSet { commandHotKey.save(to: defaults, prefix: "commandHotKey") } }
    @Published var commandHotKeyError: String?
    /// The engine Command Mode uses: "claude" (default) or "openai" (the API endpoint). Never S1-mini.
    @Published var commandEngine: String { didSet { defaults.set(commandEngine, forKey: "commandEngine") } }

    @Published var refine: Bool { didSet { defaults.set(refine, forKey: "refine") } }
    @Published var claudeModel: String { didSet { defaults.set(claudeModel, forKey: "claudeModel") } }
    /// "claude" (default), "s1" (S1-mini, fully offline), "apple" (Apple's on-device model, macOS 26+) or "openai" (an
    /// OpenAI-compatible endpoint).
    @Published var cleanupEngine: String { didSet { defaults.set(cleanupEngine, forKey: "cleanupEngine") } }
    @Published var s1Fallback: Bool { didSet { defaults.set(s1Fallback, forKey: "s1Fallback") } }
    /// The OpenAI-compatible endpoint (Ollama, LM Studio, OpenAI, Groq, OpenRouter…); its key is in `APIKeychain`.
    @Published var openaiBaseURL: String { didSet { defaults.set(openaiBaseURL, forKey: "openaiBaseURL") } }
    @Published var openaiModel: String { didSet { defaults.set(openaiModel, forKey: "openaiModel") } }

    @Published var autoPaste: Bool { didSet { defaults.set(autoPaste, forKey: "autoPaste") } }
    @Published var richPaste: Bool { didSet { defaults.set(richPaste, forKey: "richPaste") } }
    /// Add a space in front of a paste that follows a word or a full stop (`SmartSpacing`).
    @Published var smartSpacing: Bool { didSet { defaults.set(smartSpacing, forKey: "smartSpacing") } }
    /// In chat apps, a dictation that ends with "send it" is pasted without those words and Return is pressed (`SendIt`).
    @Published var sendIt: Bool { didSet { defaults.set(sendIt, forKey: "sendIt") } }
    @Published var showOverlay: Bool { didSet { defaults.set(showOverlay, forKey: "showOverlay") } }
    @Published var overlayPosition: OverlayController.Position {
        didSet { defaults.set(overlayPosition.rawValue, forKey: "overlayPosition") }
    }
    @Published var playSounds: Bool { didSet { defaults.set(playSounds, forKey: "playSounds") } }

    /// nil = Auto (choose from the frontmost app).
    @Published var modeOverride: DictationMode? { didSet { defaults.set(modeOverride?.rawValue, forKey: "modeOverride") } }
    /// The user's own app → mode choices (bundle ID → mode), checked before the built-in list.
    @Published var appModes: [String: DictationMode] {
        didSet { defaults.set(appModes.mapValues(\.rawValue), forKey: "appModes") }
    }
    /// Display names for `appModes`, by bundle ID.
    @Published var appNames: [String: String] { didSet { defaults.set(appNames, forKey: "appNames") } }

    /// nil = system default input.
    @Published var inputDeviceUID: String? { didSet { defaults.set(inputDeviceUID, forKey: "inputDeviceUID") } }
    @Published var inputDeviceName: String? { didSet { defaults.set(inputDeviceName, forKey: "inputDeviceName") } }

    /// "whisper" (default) or "apple" (Apple's SpeechAnalyzer, macOS 26+; Whisper whenever it's unavailable).
    @Published var speechEngine: String { didSet { defaults.set(speechEngine, forKey: "speechEngine") } }
    /// File name of the Whisper model in `ModelCatalog.whisperDirectory`.
    @Published var whisperModel: String { didSet { defaults.set(whisperModel, forKey: "whisperModel") } }

    @Published var setupCompleted: Bool { didSet { defaults.set(setupCompleted, forKey: "setupCompleted") } }
    @Published var checkForUpdates: Bool { didSet { defaults.set(checkForUpdates, forKey: "checkForUpdates") } }
    /// Dictated text in the log, for debugging. Off by default: the log keeps timings and outcomes only.
    @Published var logText: Bool { didSet { defaults.set(logText, forKey: "logText") } }

    /// How long History keeps dictations. `.session` (the default) keeps the last 10 in memory and nothing on disk.
    @Published var historyRetention: HistoryRetention {
        didSet { defaults.set(historyRetention.rawValue, forKey: "historyRetention") }
    }

    /// On-screen context: with each dictation, the window's title and the text around the cursor go to the online
    /// cleanup engine as a spelling hint (`ScreenContext`). Off by default.
    @Published var screenContext: Bool { didSet { defaults.set(screenContext, forKey: "screenContext") } }
    /// Apps the user never wants read for it (bundle ID → name), on top of `ScreenContext.builtInExclusions`.
    @Published var screenContextExcluded: [String: String] {
        didSet { defaults.set(screenContextExcluded, forKey: "screenContextExcluded") }
    }
    /// It applies now: it's on, Pro is unlocked, and the engine cleaning up is Claude or the API (the on-device
    /// engines never get it). Without Pro nothing on screen is read; the switch keeps its position for later.
    var usesScreenContext: Bool {
        screenContext && refine && ["claude", "openai"].contains(effectiveCleanupEngine)
            && LicenseManager.shared.isUnlocked(.screenContext)
    }

    /// The cleanup engine dictation uses now. It's the chosen one, except that Claude and the API need Pro: once the
    /// trial is over without a licence, cleanup runs on this Mac instead (Apple's model, else S1-mini), or not at all
    /// ("none") when neither is there. The choice itself is kept, so a licence brings it straight back.
    var effectiveCleanupEngine: String {
        guard cleanupEngine == "claude" || cleanupEngine == "openai", !LicenseManager.shared.isUnlocked(.aiCleanup) else {
            return cleanupEngine
        }
        if AppleEngines.shared.modelAvailable { return "apple" }
        return ModelCatalog.s1Mini.isInstalled ? "s1" : "none"
    }
    /// A model cleans the text up (the setting is on and there's an engine to do it).
    var cleanupActive: Bool { refine && effectiveCleanupEngine != "none" }
    /// Claude or the API is chosen, but it needs Pro and Pro is locked.
    var cleanupNeedsPro: Bool { refine && effectiveCleanupEngine != cleanupEngine }

    var usesS1: Bool { refine && effectiveCleanupEngine == "s1" }
    var usesAPI: Bool { refine && effectiveCleanupEngine == "openai" }
    var usesApple: Bool { refine && effectiveCleanupEngine == "apple" }
    /// Cleanup on this Mac (S1-mini or Apple's model): no network, and no code style, so code mode keeps the raw text.
    var usesOnDeviceCleanup: Bool { usesS1 || usesApple }

    private init() {
        let defaults = AppSettings.store // a local, so the helper below doesn't capture self before init ends
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        hotKey = HotKey.Combo.load(from: defaults)
        swapHotKey = HotKey.Combo.load(from: defaults, prefix: "swapHotKey", fallback: HotKey.Combo.defaultSwapCombo)
        commandHotKey = HotKey.Combo.load(from: defaults, prefix: "commandHotKey", fallback: HotKey.Combo.defaultCommandCombo)
        commandEngine = defaults.string(forKey: "commandEngine") ?? "claude"
        holdToTalk = defaults.bool(forKey: "holdToTalk")
        refine = bool("refine", true)
        claudeModel = defaults.string(forKey: "claudeModel") ?? "haiku"
        cleanupEngine = defaults.string(forKey: "cleanupEngine") ?? "claude"
        s1Fallback = bool("s1Fallback", true)
        openaiBaseURL = defaults.string(forKey: "openaiBaseURL") ?? "http://localhost:11434/v1"
        openaiModel = defaults.string(forKey: "openaiModel") ?? ""
        autoPaste = bool("autoPaste", true)
        richPaste = bool("richPaste", true)
        smartSpacing = bool("smartSpacing", true)
        sendIt = bool("sendIt", false)
        showOverlay = bool("showOverlay", true)
        overlayPosition = OverlayController.Position(rawValue: defaults.string(forKey: "overlayPosition") ?? "") ?? .bottom
        playSounds = bool("playSounds", true)
        modeOverride = defaults.string(forKey: "modeOverride").flatMap(DictationMode.init(rawValue:))
        appModes = (defaults.dictionary(forKey: "appModes") as? [String: String] ?? [:])
            .compactMapValues(DictationMode.init(rawValue:))
        appNames = defaults.dictionary(forKey: "appNames") as? [String: String] ?? [:]
        inputDeviceUID = defaults.string(forKey: "inputDeviceUID")
        inputDeviceName = defaults.string(forKey: "inputDeviceName")
        speechEngine = defaults.string(forKey: "speechEngine") ?? "whisper"
        // Existing installs keep the full model they already have; new ones default to the compressed one.
        whisperModel = defaults.string(forKey: "whisperModel")
            ?? (ModelCatalog.fullWhisper.isInstalled ? ModelCatalog.fullWhisper.fileName : ModelCatalog.defaultWhisper.fileName)
        // Anyone with a Whisper model already set things up with install.sh; a new Mac starts with first-run setup.
        setupCompleted = defaults.object(forKey: "setupCompleted") as? Bool ?? ModelCatalog.whisper.contains { $0.isInstalled }
        checkForUpdates = bool("checkForUpdates", true)
        logText = bool("logText", false)
        historyRetention = HistoryRetention(rawValue: defaults.string(forKey: "historyRetention") ?? "") ?? .session
        screenContext = bool("screenContext", false)
        screenContextExcluded = defaults.dictionary(forKey: "screenContextExcluded") as? [String: String] ?? [:]
    }
}
