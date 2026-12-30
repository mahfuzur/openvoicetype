import Foundation

/// Appends app-side events to the same log the script writes (~/Library/Logs/voice-to-text/dictate.log).
enum AppLog {
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/voice-to-text/dictate.log")
    private static let queue = DispatchQueue(label: "VoiceToText.AppLog")
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    static func write(_ message: String) {
        let line = "\(formatter.string(from: Date())) APP \(message)\n"
        queue.async { append(line, to: url) }
    }

    /// Adds the line to the file. A missing file is created for this user only (0600), as the script creates it: after
    /// a rotation the app's next line is usually what creates the log again, and the script sets the mode only at the
    /// next key press. `O_APPEND`, so a line the script writes at the same moment is never overwritten.
    static func append(_ line: String, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard descriptor >= 0 else { return }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try? handle.write(contentsOf: Data(line.utf8))
    }
}
