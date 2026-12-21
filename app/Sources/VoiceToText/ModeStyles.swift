import Foundation

/// Your own style for a mode (Settings → Modes): `~/.config/voice-to-text/modes/<mode>.md` replaces the built-in
/// `prompts/modes/<mode>.md`. `dictate.sh` reads it (`MODE_STYLES_DIR`), always after the cleanup rules, so a style can
/// change tone, length and formatting but not what the cleanup is allowed to do. S1-mini has a fixed prompt and
/// ignores it.
struct ModeStyles {
    /// The modes that have a style (Raw has no cleanup).
    static let modes: [DictationMode] = [.default, .chat, .email, .code, .notes]
    static let maxCharacters = 2_000
    static let shared = ModeStyles(directory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/voice-to-text/modes"))

    let directory: URL
    /// Where the built-in styles are (the app bundle's prompts).
    var builtInDirectory = Bundle.main.resourceURL?.appendingPathComponent("prompts/modes")

    private func url(_ mode: DictationMode) -> URL { directory.appendingPathComponent("\(mode.rawValue).md") }

    /// The style that ships with the app.
    func builtIn(_ mode: DictationMode) -> String {
        let text = builtInDirectory.flatMap { try? String(contentsOf: $0.appendingPathComponent("\(mode.rawValue).md"), encoding: .utf8) }
        return (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Your own style, or nil when the mode uses the built-in one (no file, or an empty one).
    func custom(_ mode: DictationMode) -> String? {
        guard let text = try? String(contentsOf: url(mode), encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The style in use.
    func current(_ mode: DictationMode) -> String { custom(mode) ?? builtIn(mode) }

    /// Saves your style. Text that is empty, or the same as the built-in, goes back to the built-in (no file).
    @discardableResult
    func save(_ text: String, for mode: DictationMode) -> Bool {
        let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxCharacters))
        guard !trimmed.isEmpty, trimmed != builtIn(mode) else { return reset(mode) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try (trimmed + "\n").write(to: url(mode), atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    /// Back to the built-in style.
    @discardableResult
    func reset(_ mode: DictationMode) -> Bool {
        guard FileManager.default.fileExists(atPath: url(mode).path) else { return true }
        return (try? FileManager.default.removeItem(at: url(mode))) != nil
    }
}
