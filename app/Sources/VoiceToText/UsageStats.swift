import Combine
import Foundation

/// How much you've dictated: counts per day (dictations, words, seconds spoken), for the Home pane. **Numbers only**:
/// no text, no app names. Kept in `stats.json` in the app's data folder (0600), on this Mac and nowhere else.
final class UsageStats: ObservableObject {
    struct Day: Codable, Equatable {
        var dictations = 0
        var words = 0
        var seconds = 0.0
    }

    static let shared: UsageStats = {
        // Developer modes (snapshots, self-tests) must not count or rewrite the real file.
        let developerRun = CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
        return UsageStats(url: developerRun ? nil : ModelCatalog.directory.deletingLastPathComponent()
            .appendingPathComponent("stats.json"))
    }()

    /// What a person types on average, for "time saved".
    static let typingWordsPerMinute = 40.0
    private static let keptDays = 400

    @Published private(set) var days: [String: Day] = [:]

    private let url: URL?
    private let calendar: Calendar
    private let now: () -> Date

    init(url: URL?, days: [String: Day]? = nil, calendar: Calendar = .current, now: @escaping () -> Date = Date.init) {
        self.url = url
        self.calendar = calendar
        self.now = now
        if let days {
            self.days = days
        } else if let url, let data = try? Data(contentsOf: url),
                  let saved = try? JSONDecoder().decode([String: Day].self, from: data) {
            self.days = saved
        }
    }

    /// Counts one finished dictation.
    func record(text: String, speechSeconds: Double) {
        let words = Self.wordCount(text)
        guard words > 0 else { return }
        var day = days[key(now())] ?? Day()
        day.dictations += 1
        day.words += words
        day.seconds += max(0, speechSeconds)
        days[key(now())] = day
        if days.count > Self.keptDays {
            for old in days.keys.sorted().prefix(days.count - Self.keptDays) { days[old] = nil }
        }
        save()
    }

    func reset() {
        days = [:]
        save()
    }

    var totalWords: Int { days.values.reduce(0) { $0 + $1.words } }
    var totalDictations: Int { days.values.reduce(0) { $0 + $1.dictations } }
    var totalSeconds: Double { days.values.reduce(0) { $0 + $1.seconds } }

    /// Typing these words at 40 words a minute, minus the time spent speaking them.
    var minutesSaved: Double { max(0, Double(totalWords) / Self.typingWordsPerMinute - totalSeconds / 60) }

    /// Words per minute while speaking, or nil before there's enough to tell.
    var speakingWordsPerMinute: Int? {
        totalSeconds >= 30 ? Int((Double(totalWords) / (totalSeconds / 60)).rounded()) : nil
    }

    /// Days in a row with a dictation, ending today (or yesterday, so the streak isn't "lost" before today's first one).
    var streak: Int {
        var day = calendar.startOfDay(for: now())
        if days[key(day)] == nil { day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
        var count = 0
        while days[key(day)] != nil, let previous = calendar.date(byAdding: .day, value: -1, to: day) {
            count += 1
            day = previous
        }
        return count
    }

    /// The last `count` days, oldest first, with each day's words.
    func recentDays(_ count: Int) -> [(date: Date, words: Int, isToday: Bool)] {
        let today = calendar.startOfDay(for: now())
        return (0..<count).reversed().compactMap { back in
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            return (day, days[key(day)]?.words ?? 0, back == 0)
        }
    }

    static func wordCount(_ text: String) -> Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }

    /// "3 h 20 min" or "45 min".
    static func duration(minutes: Double) -> String {
        let whole = Int(minutes.rounded())
        if whole < 1 { return "0 min" }
        return whole >= 60 ? "\(whole / 60) h \(whole % 60) min" : "\(whole) min"
    }

    private func key(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func save() {
        guard let url, let data = try? JSONEncoder().encode(days) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
