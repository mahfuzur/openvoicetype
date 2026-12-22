import Combine
import Foundation

/// How long dictations stay in History. The default keeps nothing on disk.
enum HistoryRetention: String, CaseIterable, Identifiable {
    case session, day, week, month, forever

    var id: String { rawValue }

    var title: String {
        switch self {
        case .session: "Until I quit"
        case .day: "For a day"
        case .week: "For a week"
        case .month: "For 30 days"
        case .forever: "Until I clear it"
        }
    }

    /// How old an entry may get, or nil for no limit.
    var maxAge: TimeInterval? {
        switch self {
        case .session, .forever: nil
        case .day: 86_400
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        }
    }

    var keepsOnDisk: Bool { self != .session }
}

/// Recent dictations: Whisper's text next to the cleaned text, for the History pane, the Recent Dictations menu and
/// for swapping the last paste between the two (⌃⌥Z).
///
/// By default (`.session`) it holds the last 10 **in memory only**: nothing is written to disk and they're gone when
/// the app quits. When the user chooses to keep history, the entries are also written to `history.json` in the app's
/// data folder (0600, this Mac only), limited by age and to the newest `diskLimit`.
final class DictationHistory: ObservableObject {
    struct Entry: Identifiable {
        var id = UUID()
        let date: Date
        let appName: String
        let mode: DictationMode
        /// Whisper's transcript, as it would be pasted (dictionary and output filter applied).
        let raw: String
        /// The cleanup, or nil when there was none. When the meaning guard turned it down, this is the rejected one.
        let cleaned: String?
        /// The meaning guard's reason, when it pasted Whisper's text instead of the cleanup.
        let guardReason: String?
        /// Where it was pasted. nil for an entry read back from the file: that one can be copied, never swapped.
        let target: PasteTarget?
        /// It went into the app (not just onto the clipboard), so ⌘Z can take it back.
        var wasPasted: Bool
        /// Whisper's text is the one in the app now (the guard used it, or the user swapped to it).
        var showingRaw: Bool
        /// What smart spacing put in front of the paste (" " or ""): a swap pastes the other version with the same.
        var prefix = ""

        /// The version in the app now.
        var shown: String { showingRaw ? raw : cleaned ?? raw }

        /// The other version of the text, if there is one.
        var alternative: String? {
            guard let cleaned, cleaned != raw else { return nil }
            return showingRaw ? cleaned : raw
        }
    }

    /// What the file holds for one entry: the text and the app's name, nothing about the window.
    private struct Saved: Codable {
        let id: UUID
        let date: Date
        let appName: String
        let mode: String
        let raw: String
        let cleaned: String?
        let guardReason: String?
        let showingRaw: Bool
    }

    static let sessionLimit = 10
    static let diskLimit = 1_000

    /// The app's own history: the file in the app's data folder, and the user's choice of how long to keep it.
    /// Developer modes (snapshots, self-tests) never read or write the real file.
    static func forApp(settings: AppSettings = .shared) -> DictationHistory {
        let developerRun = CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
        return DictationHistory(url: developerRun ? nil : ModelCatalog.directory.deletingLastPathComponent()
            .appendingPathComponent("history.json"), retention: developerRun ? .session : settings.historyRetention)
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var retention: HistoryRetention

    private let url: URL?
    private let now: () -> Date

    init(url: URL? = nil, retention: HistoryRetention = .session, now: @escaping () -> Date = Date.init) {
        self.url = url
        self.retention = retention
        self.now = now
        guard let url else { return }
        if retention.keepsOnDisk {
            if let data = try? Data(contentsOf: url), let saved = try? Self.decoder.decode([Saved].self, from: data) {
                entries = saved.map {
                    Entry(id: $0.id, date: $0.date, appName: $0.appName, mode: DictationMode(rawValue: $0.mode) ?? .default,
                          raw: $0.raw, cleaned: $0.cleaned, guardReason: $0.guardReason, target: nil, wasPasted: false,
                          showingRaw: $0.showingRaw)
                }
                let before = entries.count
                prune()
                if entries.count != before { save() }
            }
        } else {
            // Keeping is off: no file may stay behind (one would be left if the app was killed mid-change).
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// The last dictation of this session, for the swap key and Command Mode. An entry read back from the file doesn't
    /// count: its paste is long gone.
    var last: Entry? { entries.first.flatMap { $0.target == nil ? nil : $0 } }

    func add(_ entry: Entry) {
        entries.insert(entry, at: 0)
        prune()
        save()
    }

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    func clear() {
        entries = []
        save()
    }

    /// Changes how long history is kept. Going back to `.session` deletes the file and keeps the last 10 in memory.
    func setRetention(_ new: HistoryRetention) {
        guard new != retention else { return }
        retention = new
        prune()
        save()
    }

    /// Something else was pasted since (a Command Mode result): ⌘Z would no longer undo the dictation, so a swap only copies.
    func invalidateLast() {
        guard last != nil else { return }
        entries[0].wasPasted = false
    }

    /// After a swap: the other version is now in the app.
    func swappedLast(pasted: Bool) {
        guard last != nil else { return }
        entries[0].showingRaw.toggle()
        entries[0].wasPasted = pasted
        save()
    }

    private func prune() {
        if let maxAge = retention.maxAge {
            let oldest = now().addingTimeInterval(-maxAge)
            entries.removeAll { $0.date < oldest }
        }
        let limit = retention.keepsOnDisk ? Self.diskLimit : Self.sessionLimit
        if entries.count > limit { entries.removeLast(entries.count - limit) }
    }

    private func save() {
        guard let url else { return }
        let manager = FileManager.default
        guard retention.keepsOnDisk, !entries.isEmpty else {
            try? manager.removeItem(at: url)
            return
        }
        let saved = entries.map {
            Saved(id: $0.id, date: $0.date, appName: $0.appName, mode: $0.mode.rawValue, raw: $0.raw, cleaned: $0.cleaned,
                  guardReason: $0.guardReason, showingRaw: $0.showingRaw)
        }
        guard let data = try? Self.encoder.encode(saved) else { return }
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Written to a file that is 0600 from its first byte, then moved over the old one in one step.
        let fresh = url.appendingPathExtension("new")
        try? manager.removeItem(at: fresh)
        guard manager.createFile(atPath: fresh.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(fresh.path, url.path) != 0 { try? manager.removeItem(at: fresh) }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}
