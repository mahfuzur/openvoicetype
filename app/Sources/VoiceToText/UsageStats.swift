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

    /// Days with at least one dictation.
    var activeDays: Int { days.count }

    /// The longest run of days in a row with a dictation (within the days that are kept).
    var longestStreak: Int {
        var best = 0
        var run = 0
        var previous: Date?
        for date in days.keys.sorted().compactMap(date(fromKey:)) {
            if let previous, let next = calendar.date(byAdding: .day, value: 1, to: previous),
               calendar.isDate(next, inSameDayAs: date) {
                run += 1
            } else {
                run = 1
            }
            best = max(best, run)
            previous = date
        }
        return best
    }

    /// One square of the activity calendar.
    struct ActivityDay: Equatable {
        let date: Date
        let words: Int
        let isToday: Bool
    }

    /// The last `count` weeks as columns of a calendar, oldest first and ending with this week. Each column is that
    /// week's seven days in the calendar's own order (Sunday or Monday first); a day after today is nil.
    func weeks(_ count: Int) -> [[ActivityDay?]] {
        let today = calendar.startOfDay(for: now())
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start else { return [] }
        return (0..<max(0, count)).reversed().map { back in
            (0..<7).map { offset in
                guard let day = calendar.date(byAdding: .day, value: offset - 7 * back, to: thisWeek), day <= today else { return nil }
                return ActivityDay(date: day, words: days[key(day)]?.words ?? 0, isToday: day == today)
            }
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

    private func date(fromKey key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private func save() {
        guard let url, let data = try? JSONEncoder().encode(days) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
