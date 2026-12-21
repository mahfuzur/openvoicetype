import Foundation

/// ~/.config/voice-to-text/snippets.json, shared with the CLI: saved text that a spoken trigger inserts. `dictate.sh`
/// does the inserting (`snippets`): a dictation that is exactly a trigger becomes the text with no cleanup model, and a
/// trigger inside a sentence is swapped in after the cleanup, so the model only ever sees the trigger.
final class SnippetsFile: ObservableObject {
    struct Snippet: Identifiable, Equatable, Codable {
        var id = UUID()
        /// What you say, up to `maxTrigger` characters.
        var trigger: String
        /// What gets typed, up to `maxText` characters; it can span lines and use {date}, {time}…
        var text: String

        enum CodingKeys: String, CodingKey { case trigger, text }
    }

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/voice-to-text/snippets.json")
    static let maxTrigger = 60
    static let maxText = 4_000

    @Published var snippets: [Snippet] = [] { didSet { save() } }

    /// nil keeps everything in memory (the snapshots' samples).
    private let url: URL?
    private var loading = false

    init(url: URL? = SnippetsFile.url, samples: [Snippet] = []) {
        self.url = url
        if url == nil { snippets = samples } else { load() }
    }

    func load() {
        guard let url else { return }
        loading = true
        defer { loading = false }
        guard let data = try? Data(contentsOf: url) else { return snippets = [] }
        // Entry by entry, so one broken entry (edited by hand) doesn't hide the rest.
        let entries = (try? JSONSerialization.jsonObject(with: data)) as? [Any] ?? []
        snippets = entries.compactMap { entry in
            guard let item = entry as? [String: Any], let trigger = item["trigger"] as? String,
                  let text = item["text"] as? String else { return nil }
            return Snippet(trigger: trigger, text: text)
        }
    }

    /// Why this trigger and text can't be saved, or nil. `editing` is the snippet being changed (it may keep its trigger).
    func problem(trigger: String, text: String, editing: UUID? = nil) -> String? {
        let key = Self.normalized(trigger)
        if key.isEmpty { return "Say what triggers it, in letters or digits" }
        if trigger.count > Self.maxTrigger { return "The trigger can be \(Self.maxTrigger) characters at most" }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Add the text to insert" }
        if text.count > Self.maxText { return "The text can be \(Self.maxText) characters at most (now \(text.count))" }
        if snippets.contains(where: { $0.id != editing && Self.normalized($0.trigger) == key }) {
            return "Another snippet already uses this trigger"
        }
        return nil
    }

    /// How the script compares triggers: lower case, letters, digits and apostrophes only, single spaces.
    static func normalized(_ trigger: String) -> String {
        var words: [String] = []
        var word = ""
        for scalar in trigger.lowercased().unicodeScalars {
            if scalar == "\u{2018}" || scalar == "\u{2019}" || scalar == "'" {
                word.append("'")
            } else if CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
                        || CharacterSet.nonBaseCharacters.contains(scalar) {
                word.unicodeScalars.append(scalar)
            } else if !word.isEmpty {
                words.append(word)
                word = ""
            }
        }
        if !word.isEmpty { words.append(word) }
        return words.joined(separator: " ")
    }

    private func save() {
        guard !loading, let url else { return }
        // Nothing to write and no file yet: don't create one.
        if snippets.isEmpty && !FileManager.default.fileExists(atPath: url.path) { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(snippets) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Snippets can hold an address or a phone number: only this user can read the file.
        if FileManager.default.fileExists(atPath: url.path) {
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } else {
            FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }
}
