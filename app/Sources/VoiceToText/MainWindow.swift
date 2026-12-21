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
    case home, history, dictionary, modes, license

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .history: "History"
        case .dictionary: "Dictionary"
        case .modes: "Modes"
        case .license: "OpenVoiceType Pro"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .history: "clock.arrow.circlepath"
        case .dictionary: "character.book.closed"
        case .modes: "rectangle.3.group"
        case .license: "checkmark.seal"
        }
    }
}

final class MainNavigation: ObservableObject {
    @Published var section: MainSection = .home
}

/// The main window: Home (how much you've dictated, what's set up), History, Dictionary, Modes and the licence.
/// The menu-bar icon stays the quick way in; this is the place to look around.
final class MainWindowController: NSWindowController {
    private let navigation = MainNavigation()
    private let license: LicenseManager

    init(actions: AppActions, history: DictationHistory, stats: UsageStats = .shared, license: LicenseManager = .shared) {
        self.license = license
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "OpenVoiceType"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: MainView(
            navigation: navigation, actions: actions, history: history, stats: stats, license: license))
        window.setContentSize(NSSize(width: 900, height: 620))
        window.minSize = NSSize(width: 820, height: 560)
        window.center()
        window.setFrameAutosaveName("OpenVoiceTypeMainWindow")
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
                case .dictionary: EmbeddedPane(title: "Dictionary",
                                               subtitle: "Names and terms to spell exactly, and fixes for words that are misheard.") {
                    DictionaryPane()
                }
                case .modes: EmbeddedPane(title: "Modes",
                                          subtitle: "How the text is styled, chosen by the app you're dictating into.") {
                    ModesPane()
                }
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

    private var sections: [MainSection] {
        MainSection.allCases.filter { $0 != .license || license.config != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 30, height: 30)
                Text("OpenVoiceType").font(.system(size: 14, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 14)

            ForEach(sections) { section in
                SidebarRow(title: section == .license ? "Pro" : section.title, symbol: section.symbol,
                           selected: navigation.section == section) { navigation.section = section }
            }
            Spacer(minLength: 12)
            if license.config != nil {
                SidebarLicenseCard(license: license) { navigation.section = .license }
                    .padding(.bottom, 8)
            }
            SidebarRow(title: "Settings…", symbol: "gearshape", selected: false) { actions.openSettings() }
        }
        .padding(.horizontal, 10)
        .padding(.top, 44) // below the window's close, minimize and zoom buttons
        .padding(.bottom, 12)
        .background(SidebarMaterial())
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
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: license.state == .free ? "lock" : "checkmark.seal.fill")
                        .foregroundStyle(license.state == .free ? AnyShapeStyle(Color.secondary) : AnyShapeStyle(Brand.gradient))
                    Text(license.state.title).font(.system(size: 12, weight: .medium))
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
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.06)))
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

/// A Settings pane (a grouped form) shown inside the main window under a title.
struct EmbeddedPane<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: title, subtitle: subtitle)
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
                             detail: stats.speakingWordsPerMinute.map { "at \($0) words a minute" } ?? "since you started")
                    StatTile(symbol: "clock", value: UsageStats.duration(minutes: stats.minutesSaved), label: "Time saved",
                             detail: "against typing it all")
                    StatTile(symbol: "mic", value: stats.totalDictations.formatted(), label: "Dictations",
                             detail: stats.totalDictations == 0 ? "none yet" : "about \(stats.totalWords / max(1, stats.totalDictations)) words each")
                    StatTile(symbol: "flame", value: stats.streak == 1 ? "1 day" : "\(stats.streak) days", label: "Streak",
                             detail: stats.streak == 0 ? "dictate today to start one" : "days in a row")
                }

                DailyWordsChart(days: stats.recentDays(14))

                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("How it's set up").font(.headline)
                        setupRow("Speech", speechSummary)
                        Divider()
                        HStack(spacing: 8) {
                            setupRow("Cleanup", cleanupSummary)
                            if settings.cleanupNeedsPro {
                                Button("Get Pro") { navigation.section = .license }
                            }
                            Button("Change…") { actions.openSettings() }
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
                Text("These counts are numbers only, kept on this Mac; your words are never stored. Time saved compares "
                    + "speaking with typing at \(Int(UsageStats.typingWordsPerMinute)) words a minute.")
                    .font(.caption).foregroundColor(.secondary)
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 24)
        }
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
                Text(detail).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Words per day for the last two weeks: one series, one colour, thin bars on a single baseline. The header line reads
/// out today's count, or the day under the pointer; each bar also has a tooltip and an accessibility value.
struct DailyWordsChart: View {
    let days: [(date: Date, words: Int, isToday: Bool)]
    @StoredState private var hovered: Int?
    @Environment(\.colorScheme) private var scheme

    private static let plotHeight: CGFloat = 96
    private static let dayFormat: Date.FormatStyle = .dateTime.weekday(.wide).day().month(.abbreviated)

    var body: some View {
        let peak = max(days.map(\.words).max() ?? 0, 1)
        let shown = hovered.flatMap { days.indices.contains($0) ? days[$0] : nil } ?? days.last
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Words a day").font(.headline)
                    Text("last 14 days").foregroundColor(.secondary)
                    Spacer()
                    if let shown {
                        Text((shown.isToday ? "Today" : shown.date.formatted(Self.dayFormat))
                            + " · \(shown.words.formatted()) word\(shown.words == 1 ? "" : "s")")
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                }
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                        VStack(spacing: 6) {
                            ZStack(alignment: .bottom) {
                                Color.clear // the whole column is the hover target, not just the bar
                                UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                                    .fill(Brand.bar(scheme).opacity(hovered == nil || hovered == index ? 1 : 0.45))
                                    .frame(maxWidth: 20)
                                    .frame(height: day.words == 0 ? 0 : max(3, Self.plotHeight * CGFloat(day.words) / CGFloat(peak)))
                            }
                            .frame(height: Self.plotHeight)
                            .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.15)).frame(height: 1) }
                            Text(day.date.formatted(.dateTime.weekday(.narrow)))
                                .font(.system(size: 10, weight: day.isToday ? .bold : .regular))
                                .foregroundColor(day.isToday ? .primary : .secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .onHover { inside in hovered = inside ? index : (hovered == index ? nil : hovered) }
                        .help("\(day.date.formatted(Self.dayFormat)): \(day.words.formatted()) words")
                        .accessibilityElement()
                        .accessibilityLabel(day.date.formatted(Self.dayFormat))
                        .accessibilityValue("\(day.words) words")
                    }
                }
                if peak <= 1 && (days.map(\.words).max() ?? 0) == 0 {
                    Text("Nothing dictated in the last two weeks yet.").font(.caption).foregroundColor(.secondary)
                }
            }
        }
    }
}

// MARK: - History

struct HistoryPane: View {
    @ObservedObject var history: DictationHistory

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PaneHeader(title: "History",
                           subtitle: "Your last 10 dictations. They're kept in memory only and are gone when you quit.")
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
                    ForEach(history.entries) { entry in
                        Card { HistoryEntryView(entry: entry, compact: false) }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 24)
        }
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
