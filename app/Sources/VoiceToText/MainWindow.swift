import AppKit
import SwiftUI

/// The app's colours, taken from its icon (a blue-to-violet waveform on dark navy).
enum Brand {
    static let blue = Color(red: 0.353, green: 0.659, blue: 1.0)
    static let violet = Color(red: 0.706, green: 0.612, blue: 1.0)
    /// The icon's own gradient: for marks and badges on any background.
    static let gradient = LinearGradient(colors: [blue, violet], startPoint: .leading, endPoint: .trailing)
    /// A deeper pair that white text stays readable on: for filled buttons.
    static let buttonGradient = LinearGradient(colors: [Color(red: 0.184, green: 0.435, blue: 0.871),
                                                        Color(red: 0.427, green: 0.310, blue: 0.878)],
                                               startPoint: .leading, endPoint: .trailing)
    /// The chart's one colour, a step chosen for each appearance (both pass the contrast and lightness checks).
    static func bar(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.298, green: 0.592, blue: 0.961) : Color(red: 0.184, green: 0.435, blue: 0.871)
    }
}

enum MainSection: String, CaseIterable, Identifiable {
    case home, history, dictionary, modes, general, speech, cleanup, about, license

    /// The sidebar's two groups: what you use, and how the app is set up. The licence has its own card below them.
    static let library: [MainSection] = [.home, .history, .dictionary, .modes]
    static let settings: [MainSection] = [.general, .speech, .cleanup, .about]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .history: "History"
        case .dictionary: "Dictionary"
        case .modes: "Modes"
        case .general: "General"
        case .speech: "Speech"
        case .cleanup: "Cleanup"
        case .about: "About"
        case .license: "OpenVoiceType Pro"
        }
    }

    /// The line under a pane's title.
    var subtitle: String {
        switch self {
        case .dictionary: "Names and terms to spell exactly, fixes for misheard words, and snippets."
        case .modes: "How the text is styled, chosen by the app you're dictating into."
        case .general: "Shortcuts, the microphone, pasting and permissions."
        case .speech: "What turns your voice into text. It runs on this Mac."
        case .cleanup: "What tidies the text after it's transcribed."
        case .about: "The version, updates, credits and help."
        case .home, .history, .license: ""
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .history: "clock.arrow.circlepath"
        case .dictionary: "character.book.closed"
        case .modes: "rectangle.3.group"
        case .general: "gearshape"
        case .speech: "waveform"
        case .cleanup: "sparkles"
        case .about: "info.circle"
        case .license: "checkmark.seal"
        }
    }
}

final class MainNavigation: ObservableObject {
    @Published var section: MainSection = .home
}

/// The app's one window: Home (how much you've dictated, what's set up), History, Dictionary, Modes, the settings
/// (General, Speech, Cleanup, About) and the licence. The menu-bar icon stays the quick way in.
final class MainWindowController: NSWindowController {
    private let navigation = MainNavigation()
    private let license: LicenseManager

    init(actions: AppActions, history: DictationHistory, stats: UsageStats = .shared, license: LicenseManager = .shared) {
        self.license = license
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "OpenVoiceType"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: MainView(
            navigation: navigation, actions: actions, history: history, stats: stats, license: license))
        window.setContentSize(NSSize(width: 940, height: 680))
        window.minSize = NSSize(width: 820, height: 560)
        window.center()
        // A new name: the frame saved under the old one was sized for the window before it held the settings.
        window.setFrameAutosaveName("OpenVoiceTypeWindow")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ section: MainSection? = nil) {
        if let section { navigation.section = section }
        license.refresh()
        NSApp.activate(ignoringOtherApps: true) // an accessory app's window doesn't come forward by itself
        window?.makeKeyAndOrderFront(nil)
    }
}

struct MainView: View {
    @ObservedObject var navigation: MainNavigation
    let actions: AppActions
    let history: DictationHistory
    let stats: UsageStats
    @ObservedObject var license: LicenseManager

    var body: some View {
        HStack(spacing: 0) {
            MainSidebar(navigation: navigation, actions: actions, license: license)
                .frame(width: 216)
            Group {
                switch navigation.section {
                case .home: HomePane(navigation: navigation, actions: actions, history: history, stats: stats, license: license)
                case .history: HistoryPane(history: history)
                case .dictionary: EmbeddedPane(section: .dictionary) { DictionaryPane() }
                case .modes: EmbeddedPane(section: .modes) { ModesPane() }
                case .general: EmbeddedPane(section: .general) { GeneralPane(actions: actions) }
                case .speech: EmbeddedPane(section: .speech) { SpeechPane() }
                case .cleanup: EmbeddedPane(section: .cleanup) { CleanupPane(actions: actions) }
                case .about: EmbeddedPane(section: .about) { AboutPane(actions: actions) }
                case .license: LicensePane(license: license)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.10)).frame(width: 1) }
        }
        .frame(minWidth: 820, minHeight: 560)
        .ignoresSafeArea()
    }
}

// MARK: - Sidebar

/// The system's sidebar material (the desktop tints it, as in Finder and Mail).
struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct MainSidebar: View {
    @ObservedObject var navigation: MainNavigation
    let actions: AppActions
    @ObservedObject var license: LicenseManager

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 30, height: 30)
                Text("OpenVoiceType").font(.system(size: 14, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 14)

            rows(MainSection.library)
            Text("Settings")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 16)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            rows(MainSection.settings)
            Spacer(minLength: 12)
            if license.config != nil {
                SidebarLicenseCard(license: license, selected: navigation.section == .license) { navigation.section = .license }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 44) // below the window's close, minimize and zoom buttons
        .padding(.bottom, 12)
        .background(SidebarMaterial())
    }

    private func rows(_ sections: [MainSection]) -> some View {
        ForEach(sections) { section in
            SidebarRow(title: section.title, symbol: section.symbol, selected: navigation.section == section) {
                navigation.section = section
            }
        }
    }
}

struct SidebarRow: View {
    let title: String
    let symbol: String
    let selected: Bool
    let action: () -> Void
    @StoredState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).frame(width: 18)
                    .foregroundColor(selected ? .accentColor : .secondary)
                Text(title)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13, weight: selected ? .medium : .regular))
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7)
                .fill(Color.primary.opacity(selected ? 0.10 : hovering ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// The licence at a glance: the trial's days, a way to buy, or a quiet "Pro".
struct SidebarLicenseCard: View {
    @ObservedObject var license: LicenseManager
    var selected = false
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: license.state == .free ? "lock" : "checkmark.seal.fill")
                        .foregroundStyle(license.state == .free ? AnyShapeStyle(Color.secondary) : AnyShapeStyle(Brand.gradient))
                    Text(license.state.title).font(.system(size: 12, weight: .medium))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary)
                }
                switch license.state {
                case .trial(let days):
                    ProgressView(value: Double(LicenseConfig.trialDays - days), total: Double(LicenseConfig.trialDays))
                        .tint(Brand.blue)
                    Text("Buy once to keep Pro").font(.caption).foregroundColor(.secondary)
                case .free:
                    Text("Unlock Claude cleanup and Command Mode").font(.caption).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                default:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(selected ? 0.10 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor.opacity(selected ? 0.6 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Shared pieces

/// A pane's title and one line about it.
struct PaneHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 24, weight: .bold))
            Text(subtitle).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A rounded panel, like a grouped form's section.
struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// A hotkey drawn as a key.
struct KeyCap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.14)))
    }
}

/// A small "Pro" tag next to something that needs the licence.
struct ProBadge: View {
    var body: some View {
        Text("PRO")
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(Brand.buttonGradient))
            .accessibilityLabel("Needs OpenVoiceType Pro")
    }
}

/// A Settings pane (a grouped form, which scrolls by itself) shown inside the main window under a title.
struct EmbeddedPane<Content: View>: View {
    let section: MainSection
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: section.title, subtitle: section.subtitle)
                .padding(.horizontal, 28)
                .padding(.top, 34)
                .padding(.bottom, 4)
            content.scrollContentBackground(.hidden).padding(.horizontal, 8)
        }
    }
}

// MARK: - Home

struct HomePane: View {
    @ObservedObject var navigation: MainNavigation
    let actions: AppActions
    @ObservedObject var history: DictationHistory
    @ObservedObject var stats: UsageStats
    @ObservedObject var license: LicenseManager
    @ObservedObject private var settings = AppSettings.shared

    private static let tiles = Array(repeating: GridItem(.flexible(minimum: 120), spacing: 12, alignment: .top), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PaneHeader(title: "Home", subtitle: settings.holdToTalk
                    ? "Hold the dictation key, speak, and let go. The text lands where your cursor is."
                    : "Press the dictation key, speak, and press it again. The text lands where your cursor is.")

                HStack(spacing: 14) {
                    shortcut("Dictate", settings.hotKey.label)
                    shortcut("Edit by voice", settings.commandHotKey.label, pro: !license.isUnlocked(.commandMode))
                    shortcut("Swap last paste", settings.swapHotKey.label)
                }

                LazyVGrid(columns: Self.tiles, alignment: .leading, spacing: 12) {
                    StatTile(symbol: "text.word.spacing", value: stats.totalWords.formatted(), label: "Words dictated",
                             detail: wordsDetail)
                    StatTile(symbol: "clock", value: UsageStats.duration(minutes: stats.minutesSaved), label: "Time saved",
                             detail: "against typing it all")
                    StatTile(symbol: "speedometer", value: speedValue, label: "Speaking speed", detail: speedDetail)
                    StatTile(symbol: "mic", value: UsageStats.duration(minutes: stats.totalSeconds / 60), label: "Time dictating",
                             detail: "spoken in total")
                }

                ActivityCard(stats: stats)

                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("How it's set up").font(.headline)
                        HStack(spacing: 8) {
                            setupRow("Speech", speechSummary)
                            Button("Change…") { navigation.section = .speech }
                        }
                        Divider()
                        HStack(spacing: 8) {
                            setupRow("Cleanup", cleanupSummary)
                            if settings.cleanupNeedsPro {
                                Button("Get Pro") { navigation.section = .license }
                            }
                            Button("Change…") { navigation.section = .cleanup }
                        }
                    }
                }

                if let last = history.entries.first {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Last dictation").font(.headline)
                                Spacer()
                                Button("All History") { navigation.section = .history }.buttonStyle(.link)
                            }
                            HistoryEntryView(entry: last, compact: true)
                        }
                    }
                }
                Text(countsNote)
                    .font(.caption).foregroundColor(.secondary)
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 24)
        }
    }

    // The tiles' small print, built in steps: a long expression inside the view can be too much for the type checker
    // of some Swift versions (see `screenContextFooter`).
    private var wordsDetail: String {
        let count = stats.totalDictations
        if count == 0 { return "none yet" }
        return "in \(count.formatted()) dictation" + (count == 1 ? "" : "s")
    }

    private var speedValue: String {
        guard let speed = stats.speakingWordsPerMinute else { return "–" }
        return "\(speed) wpm"
    }

    private var speedDetail: String {
        if stats.speakingWordsPerMinute == nil { return "after 30 s of speech" }
        return "typing is about \(Int(UsageStats.typingWordsPerMinute))"
    }

    private var countsNote: String {
        var text: String = history.retention.keepsOnDisk
            ? "These counts are numbers only, kept on this Mac. Your dictations are kept too, because History is set to. "
            : "These counts are numbers only, kept on this Mac; your words are never stored. "
        text += "Time saved compares speaking with typing at \(Int(UsageStats.typingWordsPerMinute)) words a minute."
        return text
    }

    private func shortcut(_ name: String, _ keys: String, pro: Bool = false) -> some View {
        HStack(spacing: 6) {
            KeyCap(label: keys)
            Text(name).foregroundColor(.secondary)
            if pro { ProBadge() }
        }
    }

    private func setupRow(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundColor(.secondary).frame(width: 64, alignment: .leading)
            Text(value).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var speechSummary: String {
        if settings.speechEngine == "apple" && AppleEngines.isSupported { return "Apple's speech engine, on this Mac" }
        let model = ModelCatalog.whisperModel(named: settings.whisperModel)
        return "Whisper" + (model.map { " (\($0.title.lowercased()))" } ?? "") + ", on this Mac"
    }

    private var cleanupSummary: String {
        guard settings.refine else { return "Off: Whisper's text is pasted as it is" }
        let chosen = Dictation.engineName(settings.cleanupEngine, settings: settings)
        guard settings.cleanupNeedsPro else {
            return chosen + (settings.usesOnDeviceCleanup ? ", on this Mac" : "")
        }
        let used = settings.effectiveCleanupEngine
        return used == "none" ? "\(chosen) needs Pro. Until then there's no cleanup: download S1-mini in Settings to clean up on this Mac"
            : "\(chosen) needs Pro. Until then \(Dictation.engineName(used, settings: settings)) cleans up on this Mac"
    }
}

/// One headline number. The number and its labels use the text colours; the symbol is only decoration.
struct StatTile: View {
    let symbol: String
    let value: String
    let label: String
    let detail: String

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: symbol).foregroundColor(.secondary)
                    Text(label).foregroundColor(.secondary)
                }
                .font(.system(size: 12))
                Text(value)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(height: 32) // one height for every tile, whether or not its number had to shrink
                Text(detail).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The days you dictated, as a calendar: a column per week, a square per day, darker for more words (one hue, four
/// steps). Above it: active days and streaks. The header reads out today, or the day under the pointer; each square
/// also has a tooltip and an accessibility value.
struct ActivityCard: View {
    @ObservedObject var stats: UsageStats
    @StoredState private var hovered: UsageStats.ActivityDay?
    /// The room the calendar has, measured from the card; it decides how many weeks are shown.
    @StoredState private var width: CGFloat = 560
    @Environment(\.colorScheme) private var scheme

    private static let gap: CGFloat = 3
    private static let minCell: CGFloat = 13
    private static let maxCell: CGFloat = 15
    private static let labelWidth: CGFloat = 14
    private static let monthRow: CGFloat = 16
    private static let steps: [Double] = [0.32, 0.54, 0.76, 1.0]
    private static let dayFormat: Date.FormatStyle = .dateTime.weekday(.wide).day().month(.abbreviated)

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Activity").font(.headline)
                    Spacer()
                    Text(readout).foregroundColor(.secondary).monospacedDigit()
                }
                HStack(alignment: .top, spacing: 32) {
                    figure(stats.activeDays, stats.activeDays == 1 ? "active day" : "active days")
                    figure(stats.streak, stats.streak == 1 ? "day in a row" : "days in a row")
                    figure(stats.longestStreak, stats.longestStreak == 1 ? "day, longest streak" : "days, longest streak")
                }
                calendar(width: width)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { area in
                        Color.clear
                            .onAppear { width = area.size.width }
                            .onChange(of: area.size.width) { width = $0 }
                    })
                HStack(spacing: 5) {
                    if stats.activeDays == 0 {
                        Text("Each day you dictate fills a square.").foregroundColor(.secondary)
                    }
                    Spacer()
                    Text("Less").foregroundColor(.secondary)
                    ForEach(0..<5) { level in
                        RoundedRectangle(cornerRadius: 3).fill(color(level: level)).frame(width: 11, height: 11)
                    }
                    Text("More").foregroundColor(.secondary)
                }
                .font(.caption)
                .accessibilityHidden(true)
            }
        }
    }

    private var readout: String {
        let today = stats.weeks(1).flatMap { $0 }.compactMap { $0 }.last
        guard let day = hovered ?? today else { return "" }
        return (day.isToday ? "Today" : day.date.formatted(Self.dayFormat)) + " · " + Self.words(day.words)
    }

    private static func words(_ count: Int) -> String { "\(count.formatted()) word\(count == 1 ? "" : "s")" }

    private func figure(_ value: Int, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value.formatted()).font(.system(size: 22, weight: .semibold, design: .rounded))
            Text(label).foregroundColor(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// As many weeks as fit (up to a year), sized so the columns fill the width.
    private func calendar(width: CGFloat) -> some View {
        let room = max(0, width - Self.labelWidth - Self.gap)
        let count = min(53, max(4, Int((room + Self.gap) / (Self.minCell + Self.gap))))
        let cell = min(Self.maxCell, (room - Self.gap * CGFloat(count - 1)) / CGFloat(count))
        let weeks = stats.weeks(count)
        let peak = max(1, weeks.flatMap { $0 }.compactMap { $0?.words }.max() ?? 1)
        let symbols = Self.weekdaySymbols
        return HStack(alignment: .top, spacing: Self.gap) {
            VStack(spacing: Self.gap) {
                Color.clear.frame(height: Self.monthRow - Self.gap)
                ForEach(0..<7, id: \.self) { row in
                    Text(row % 2 == 1 ? symbols[row] : "")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .frame(width: Self.labelWidth, height: cell, alignment: .leading)
                }
            }
            .accessibilityHidden(true)
            ForEach(Array(weeks.enumerated()), id: \.offset) { index, week in
                VStack(spacing: Self.gap) {
                    Text(Self.monthLabel(week, first: index == 0))
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .fixedSize()
                        .frame(width: cell, height: Self.monthRow - Self.gap, alignment: .leading)
                        .accessibilityHidden(true)
                    ForEach(0..<7, id: \.self) { row in
                        if let day = week[row] {
                            square(day, level: Self.level(day.words, peak: peak), size: cell)
                        } else {
                            Color.clear.frame(width: cell, height: cell)
                        }
                    }
                }
            }
        }
    }

    private func square(_ day: UsageStats.ActivityDay, level: Int, size: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(color(level: level))
            .overlay(RoundedRectangle(cornerRadius: 3)
                .strokeBorder(Color.primary.opacity(hovered == day ? 0.8 : day.isToday ? 0.45 : 0), lineWidth: 1))
            .frame(width: size, height: size)
            .onHover { inside in hovered = inside ? day : (hovered == day ? nil : hovered) }
            .help("\(day.date.formatted(Self.dayFormat)): \(Self.words(day.words))")
            .accessibilityElement()
            .accessibilityLabel(day.date.formatted(Self.dayFormat))
            .accessibilityValue(Self.words(day.words))
    }

    /// 0 for a day without dictation, then 1 to 4 by the share of the busiest day shown.
    static func level(_ words: Int, peak: Int) -> Int {
        guard words > 0 else { return 0 }
        return min(4, max(1, Int((Double(words) / Double(max(1, peak)) * 4).rounded(.up))))
    }

    /// The empty square is a grey; the others are one blue in four strengths. All sit on the card's opaque background.
    private func color(level: Int) -> Color {
        level == 0 ? Color.primary.opacity(scheme == .dark ? 0.09 : 0.07) : Brand.bar(scheme).opacity(Self.steps[level - 1])
    }

    /// Short weekday names in the calendar's order ("S", "M", …).
    private static var weekdaySymbols: [String] {
        let calendar = Calendar.current
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        return (0..<7).map { symbols[(calendar.firstWeekday - 1 + $0) % 7] }
    }

    /// The month's short name above the column where it starts (and above the first column).
    private static func monthLabel(_ week: [UsageStats.ActivityDay?], first: Bool) -> String {
        let calendar = Calendar.current
        let days = week.compactMap { $0?.date }
        guard let start = days.first else { return "" }
        if let firstOfMonth = days.first(where: { calendar.component(.day, from: $0) == 1 }) {
            return firstOfMonth.formatted(.dateTime.month(.abbreviated))
        }
        // The first column gets a label only when the next month doesn't start in the following columns' way.
        return first && calendar.component(.day, from: start) <= 14 ? start.formatted(.dateTime.month(.abbreviated)) : ""
    }
}

// MARK: - History

struct HistoryPane: View {
    @ObservedObject var history: DictationHistory
    @ObservedObject private var settings = AppSettings.shared
    @StoredState private var search = ""
    @StoredState private var confirmingClear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PaneHeader(title: "History", subtitle: subtitle)
                Card {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Keep history").font(.headline)
                            Text(retentionNote).font(.caption).foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Picker("Keep history", selection: Binding(
                            get: { history.retention },
                            set: {
                                settings.historyRetention = $0
                                history.setRetention($0)
                            })) {
                            ForEach(HistoryRetention.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                if history.entries.isEmpty {
                    Card {
                        VStack(spacing: 8) {
                            Image(systemName: "waveform").font(.system(size: 28)).foregroundStyle(Brand.gradient)
                            Text("Nothing yet").font(.headline)
                            Text("Dictate something and it shows up here, with Whisper's own text next to the cleaned one.")
                                .foregroundColor(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    }
                } else {
                    HStack(spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                            TextField("Search", text: $search, prompt: Text("Search your dictations")).textFieldStyle(.plain)
                            if !search.isEmpty {
                                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).foregroundColor(.secondary).help("Clear the search")
                            }
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.10)))
                        Button("Clear History…") { confirmingClear = true }
                    }
                    let groups = Self.groups(of: history.entries, matching: search)
                    if groups.isEmpty {
                        Text("No dictation contains \u{201C}\(search)\u{201D}.").foregroundColor(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 20)
                    } else {
                        // Lazy by row, not by day: a kept history can hold 1,000 dictations, and one day can hold
                        // hundreds. Only the rows near the visible part exist as views.
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Self.items(of: groups)) { item in
                                HistoryItemView(item: item) { history.remove($0) }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 24)
        }
        .confirmationDialog("Clear all history?", isPresented: $confirmingClear) {
            Button("Clear History", role: .destructive) { history.clear() }
        } message: {
            Text(history.retention.keepsOnDisk ? "Every dictation listed here is removed, and the file is deleted."
                : "Every dictation listed here is removed.")
        }
    }

    private var subtitle: String {
        switch history.retention {
        case .session: "Your last \(DictationHistory.sessionLimit) dictations. They're kept in memory only and are gone when you quit."
        case .day: "Your dictations from the last day, kept on this Mac."
        case .week: "Your dictations from the last week, kept on this Mac."
        case .month: "Your dictations from the last 30 days, kept on this Mac."
        case .forever: "Your dictations, kept on this Mac until you clear them."
        }
    }

    private var retentionNote: String {
        guard history.retention.keepsOnDisk else {
            return "Nothing is written to disk. Choose a time to keep your dictations after you quit."
        }
        return "Kept in a file in the app's folder on this Mac that only your account can read. Nothing is uploaded or "
            + "synced. The newest \(DictationHistory.diskLimit.formatted()) are kept; \u{201C}Until I quit\u{201D} deletes the file."
    }

    /// The entries that contain the search words, newest first, grouped by day.
    static func groups(of entries: [DictationHistory.Entry], matching search: String,
                       calendar: Calendar = .current) -> [(day: Date, entries: [DictationHistory.Entry])] {
        let wanted = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = wanted.isEmpty ? entries : entries.filter {
            $0.shown.localizedCaseInsensitiveContains(wanted) || $0.raw.localizedCaseInsensitiveContains(wanted)
                || $0.appName.localizedCaseInsensitiveContains(wanted)
        }
        var groups: [(day: Date, entries: [DictationHistory.Entry])] = []
        for entry in shown {
            let day = calendar.startOfDay(for: entry.date)
            if groups.last?.day == day {
                groups[groups.count - 1].entries.append(entry)
            } else {
                groups.append((day, [entry]))
            }
        }
        return groups
    }

    /// One line of the list: a day's title, or a dictation with its place in that day's card.
    enum Item: Identifiable {
        /// `first`: the list starts with it, so it needs no space above.
        case day(Date, first: Bool)
        /// `first` and `last` in its day: where the card's rounded ends are drawn.
        case entry(DictationHistory.Entry, first: Bool, last: Bool)

        enum ID: Hashable {
            case day(Date)
            case entry(UUID)
        }

        var id: ID {
            switch self {
            case let .day(day, _): .day(day)
            case let .entry(entry, _, _): .entry(entry.id)
            }
        }
    }

    /// The groups as one flat list, a title and then its dictations, so that the list can build each row only when
    /// it scrolls into view. (With a view per day, one busy day was still built in full.)
    static func items(of groups: [(day: Date, entries: [DictationHistory.Entry])]) -> [Item] {
        var items: [Item] = []
        items.reserveCapacity(groups.reduce(groups.count) { $0 + $1.entries.count })
        for group in groups {
            items.append(.day(group.day, first: items.isEmpty))
            for (index, entry) in group.entries.enumerated() {
                items.append(.entry(entry, first: index == 0, last: index == group.entries.count - 1))
            }
        }
        return items
    }

    static func title(of day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: Date())
        return day.formatted(sameYear ? .dateTime.weekday(.wide).day().month(.wide)
                             : .dateTime.weekday(.wide).day().month(.wide).year())
    }
}

/// One item of the list: a day's title, or a dictation on its part of the day's card. The rows of a day are
/// separate items of one lazy stack, so no view holds the whole card: each row draws its own piece of it.
struct HistoryItemView: View {
    let item: HistoryPane.Item
    let remove: (UUID) -> Void

    private static let cornerRadius: CGFloat = 12

    var body: some View {
        switch item {
        case let .day(day, first):
            Text(HistoryPane.title(of: day))
                .font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, first ? 0 : 14)
                .padding(.bottom, 6)
        case let .entry(entry, first, last):
            VStack(spacing: 0) {
                if !first { Divider().padding(.leading, 86) }
                HistoryRow(entry: entry) { remove(entry.id) }
            }
            .background(slice(RoundedRectangle(cornerRadius: Self.cornerRadius)
                    .fill(Color(nsColor: .controlBackgroundColor)), first: first, last: last))
            .overlay(slice(RoundedRectangle(cornerRadius: Self.cornerRadius)
                    .strokeBorder(Color.primary.opacity(0.08)), first: first, last: last))
        }
    }

    /// This row's part of the card. Where the card goes on above or below, its shape reaches past the row, far enough
    /// that the rounded end and the edge fall outside, and is cut off at the row: joined rows look like one card,
    /// with no line where they meet. It takes no clicks, since clipping a view doesn't stop it being hit outside.
    private func slice<Piece: View>(_ card: Piece, first: Bool, last: Bool) -> some View {
        card
            .padding(.top, first ? 0 : -2 * Self.cornerRadius)
            .padding(.bottom, last ? 0 : -2 * Self.cornerRadius)
            .clipped()
            .allowsHitTesting(false)
    }
}

/// One dictation in the list: the time, the text, where it went, and (under the pointer) Copy and Remove.
struct HistoryRow: View {
    let entry: DictationHistory.Entry
    let remove: () -> Void
    @StoredState private var hovering = false
    @StoredState private var copied = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(entry.date.formatted(date: .omitted, time: .shortened))
                .font(.caption).monospacedDigit().foregroundColor(.secondary)
                .frame(width: 62, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.shown)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundColor(.secondary)
                        .help(entry.guardReason.map { "The cleanup dropped \($0)" } ?? "")
                }
            }
            HStack(spacing: 8) {
                if copied { Text("Copied").font(.caption).foregroundColor(.secondary) }
                Menu {
                    Button("Copy") { copy(entry.shown) }
                    if let other = entry.alternative {
                        Button(entry.showingRaw ? "Copy the Cleaned Text" : "Copy Whisper's Text") { copy(other) }
                    }
                    Divider()
                    Button("Remove from History", role: .destructive, action: remove)
                } label: {
                    Image(systemName: "ellipsis")
                } primaryAction: {
                    copy(entry.shown)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Click to copy; hold for more")
                .accessibilityLabel("Copy, or more actions")
            }
            .opacity(hovering || copied ? 1 : 0.35)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Copy") { copy(entry.shown) }
            if let other = entry.alternative {
                Button(entry.showingRaw ? "Copy the Cleaned Text" : "Copy Whisper's Text") { copy(other) }
            }
            Divider()
            Button("Remove from History", role: .destructive, action: remove)
        }
    }

    private var detail: String {
        var parts: [String] = []
        if !entry.appName.isEmpty { parts.append(entry.appName) }
        if entry.mode != .default, entry.mode.title.caseInsensitiveCompare(entry.appName) != .orderedSame {
            parts.append(entry.mode.title)
        }
        if entry.guardReason != nil { parts.append("Whisper's text was kept") }
        return parts.joined(separator: " · ")
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }
}

struct HistoryEntryView: View {
    let entry: DictationHistory.Entry
    let compact: Bool
    @StoredState private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(entry.date.formatted(date: .omitted, time: .shortened))
                if !entry.appName.isEmpty { Text("· \(entry.appName)") }
                if entry.mode != .default { Text("· \(entry.mode.title)") }
                if let reason = entry.guardReason {
                    Text("· Whisper's text was kept").help("The cleanup dropped \(reason)")
                }
                Spacer()
            }
            .font(.caption).foregroundColor(.secondary)
            Text(entry.shown)
                .lineLimit(compact ? 3 : nil)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                copyButton("Copy", entry.shown)
                if let other = entry.alternative {
                    copyButton(entry.showingRaw ? "Copy the Cleaned Text" : "Copy Whisper's Text", other)
                }
                if let copied { Text(copied).font(.caption).foregroundColor(.secondary) }
            }
        }
    }

    private func copyButton(_ title: String, _ text: String) -> some View {
        Button(title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = "Copied"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = nil }
        }
        .controlSize(.small)
    }
}

// MARK: - Licence

struct LicensePane: View {
    @ObservedObject var license: LicenseManager
    @StoredState private var key = ""

    private static let proFeatures: [(String, String)] = [
        ("sparkles", "Cleanup by Claude, through your own Claude Code, or by any OpenAI-compatible API"),
        ("text.cursor", "Command Mode: select text and say how to change it"),
        ("arrow.down.circle", "Every update, for as long as the app exists"),
    ]
    private static let freeFeatures = [
        "Dictation into any app, transcribed on this Mac",
        "Cleanup on this Mac (S1-mini or Apple Intelligence)",
        "Dictionary, modes, history and the swap key",
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PaneHeader(title: "OpenVoiceType Pro", subtitle: subtitle)
                if let config = license.config {
                    statusCard
                    Card {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(isLicensed ? "Included in Pro" : "Buy once. Yours to keep.").font(.title3.weight(.semibold))
                            VStack(alignment: .leading, spacing: 9) {
                                ForEach(Self.proFeatures, id: \.1) { symbol, text in
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Image(systemName: symbol).foregroundStyle(Brand.gradient).frame(width: 18)
                                        Text(text).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            if !isLicensed {
                                HStack(spacing: 12) {
                                    Button { NSWorkspace.shared.open(config.storeURL) } label: {
                                        Text(config.price.isEmpty ? "Buy OpenVoiceType Pro" : "Buy OpenVoiceType Pro · \(config.price)")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 8)
                                            .background(RoundedRectangle(cornerRadius: 8).fill(Brand.buttonGradient))
                                    }
                                    .buttonStyle(.plain)
                                    Text("One payment. No subscription, no account.").font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                    if !isLicensed {
                        Card {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Already bought it?").font(.headline)
                                HStack {
                                    TextField("Licence key", text: $key, prompt: Text("Paste the key from your receipt email"))
                                        .textFieldStyle(.roundedBorder)
                                        .onSubmit(activate)
                                    Button(license.busy ? "Activating…" : "Activate", action: activate)
                                        .disabled(license.busy || key.trimmingCharacters(in: .whitespaces).isEmpty)
                                }
                                Text("Activating sends the key and this Mac's name to Polar, the payment service, so the key "
                                    + "knows which Macs use it. Nothing about your dictations is sent, now or later.")
                                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if let notice = license.notice {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            StatusIcon(kind: notice.isError ? .warning : .ok)
                            Text(notice.text).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Always free").font(.headline)
                            ForEach(Self.freeFeatures, id: \.self) { text in
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Image(systemName: "checkmark").foregroundColor(.secondary).frame(width: 18)
                                    Text(text)
                                }
                            }
                            Text("OpenVoiceType is open source (MIT). A copy you build from the source yourself has everything "
                                + "unlocked; buying Pro pays for the work and gets you the signed, ready-made app.")
                                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                        }
                    }
                } else {
                    Card {
                        Text("This is a community build: everything is unlocked, and no licence is needed.")
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 24)
        }
    }

    private var isLicensed: Bool {
        if case .licensed = license.state { return true }
        return license.state == .earlyAdopter
    }

    private var subtitle: String {
        switch license.state {
        case .community: "Everything is unlocked in this build."
        case .earlyAdopter: "You were here before there was a Pro: everything stays unlocked for you. Thank you."
        case .trial(let days):
            "You're trying everything for \(LicenseConfig.trialDays) days. \(days == 1 ? "This is the last day" : "\(days) days are left")."
        case .free: "The trial is over. Dictation still works; Claude cleanup and Command Mode need Pro."
        case .licensed: "Pro is active on this Mac. Thank you for paying for the work."
        }
    }

    @ViewBuilder private var statusCard: some View {
        if case .licensed(let shown) = license.state {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.seal.fill").font(.system(size: 26)).foregroundStyle(Brand.gradient)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Licensed").font(.headline)
                        Text(shown.isEmpty ? "Active on this Mac" : "Key \(shown) · active on this Mac").foregroundColor(.secondary)
                    }
                    Spacer()
                    if let portal = license.config?.portalURL {
                        Button("Manage Licence…") { NSWorkspace.shared.open(portal) }
                    }
                    Button(license.busy ? "Removing…" : "Remove from This Mac") { license.deactivate() }
                        .disabled(license.busy)
                        .help("Frees this Mac's seat so the key can be used on another Mac")
                }
            }
        }
    }

    private func activate() {
        license.activate(key) { if license.notice?.isError == false { key = "" } }
    }
}
