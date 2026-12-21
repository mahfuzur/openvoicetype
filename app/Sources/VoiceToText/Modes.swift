import AppKit

/// Writing style for the cleanup step; each maps to prompts/modes/<rawValue>.md.
enum DictationMode: String, CaseIterable {
    case `default`, chat, email, code, notes, raw

    var title: String {
        switch self {
        case .default: "Default"
        case .chat: "Chat"
        case .email: "Email"
        case .code: "Code"
        case .notes: "Notes"
        case .raw: "Raw (no cleanup)"
        }
    }

    /// Picks a mode from the app that will receive the text: the user's own choice (Settings → Modes) first,
    /// then, in a browser, the web app named in the window's title (`forWebsite`), then the built-in list.
    static func forApp(bundleID: String?, custom: [String: DictationMode] = [:], windowTitle: String? = nil) -> DictationMode {
        guard let bundleID else { return .default }
        if let mode = custom[bundleID] { return mode }
        let id = bundleID.lowercased()
        if browsers.contains(id), let mode = forWebsite(title: windowTitle) { return mode }
        if chatApps.contains(id) { return .chat }
        if emailApps.contains(id) { return .email }
        if codeApps.contains(id) || id.hasPrefix("com.jetbrains.") { return .code }
        if notesApps.contains(id) { return .notes }
        return .default
    }

    /// The mode for a web app, from the browser window's title: "Inbox (3) - me@example.com - Gmail" is email. A part of
    /// the title between separators has to be the site's name, so a page that merely mentions Slack doesn't count. The
    /// title never leaves the Mac for this.
    static func forWebsite(title: String?) -> DictationMode? {
        guard let title else { return nil }
        let parts = title.lowercased()
            .replacingOccurrences(of: #"\s+[-|\x{2013}\x{2014}\x{B7}\x{2022}]\s+"#, with: "\n", options: .regularExpression)
            .components(separatedBy: "\n")
            .map { part in
                // Unread counts and activity dots: "(3) WhatsApp", "• Discord".
                part.replacingOccurrences(of: #"\(\d+\+?\)"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{2022}*\u{25CF}")))
            }
        for part in parts {
            if emailSites.contains(part) { return .email }
            if chatSites.contains(part) { return .chat }
            if notesSites.contains(part) { return .notes }
        }
        return nil
    }

    private static let emailSites: Set<String> = ["gmail", "outlook", "proton mail", "fastmail", "yahoo mail"]
    private static let chatSites: Set<String> = [
        "slack", "discord", "whatsapp", "whatsapp web", "microsoft teams", "messenger", "telegram", "telegram web",
        "google chat",
    ]
    private static let notesSites: Set<String> = ["google docs", "notion", "confluence"]

    static let browsers: Set<String> = [
        "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome", "com.google.chrome.canary",
        "org.chromium.chromium", "company.thebrowser.browser", "company.thebrowser.dia", "com.microsoft.edgemac",
        "com.brave.browser", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "com.vivaldi.vivaldi",
        "com.operasoftware.opera", "app.zen-browser.zen", "com.kagi.kagimacos", "com.duckduckgo.macos.browser",
    ]

    private static let chatApps: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.microsoft.teams", "com.microsoft.teams2", "com.hnc.discord",
        "net.whatsapp.whatsapp", "desktop.whatsapp", "com.apple.mobilesms", "ru.keepcoder.telegram",
        "org.telegram.desktop", "com.facebook.archon", "com.skype.skype",
    ]
    private static let emailApps: Set<String> = [
        "com.apple.mail", "com.microsoft.outlook", "com.readdle.smartemail-mac", "com.readdle.sparkdesktop",
        "com.superhuman.electron",
    ]
    private static let codeApps: Set<String> = [
        "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.todesktop.230313mzl4w4u92", "com.apple.dt.xcode",
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable", "com.mitchellh.ghostty", "dev.zed.zed",
        "com.sublimetext.4", "com.vscodium",
    ]
    private static let notesApps: Set<String> = [
        "com.apple.notes", "notion.id", "md.obsidian", "net.shinyfrog.bear", "com.apple.iwork.pages",
        "com.microsoft.word", "com.apple.textedit",
    ]
}

/// The app that has focus (and will receive the paste), and the mode to use for it.
struct DictationContext {
    let mode: DictationMode
    let appName: String
    let bundleID: String?

    /// `override` nil means "Auto": choose from the frontmost app, using the user's app → mode choices.
    /// `windowTitle` is the focused window's title, which says which web app is open in a browser.
    static func current(override: DictationMode?, custom: [String: DictationMode] = [:],
                        windowTitle: String? = nil) -> DictationContext {
        let app = NSWorkspace.shared.frontmostApplication
        let bundleID = app?.bundleIdentifier
        let mode = override ?? DictationMode.forApp(bundleID: bundleID, custom: custom, windowTitle: windowTitle)
        return DictationContext(mode: mode, appName: app?.localizedName ?? "", bundleID: bundleID)
    }
}
