import Foundation

/// Smart spacing: a dictation pasted right after a word or a full stop gets a space in front, so "Hello.|" plus
/// "How are you" doesn't become "Hello.How are you". The character before the cursor is read through Accessibility
/// on this Mac and never sent anywhere. Where the app doesn't say what's before the cursor, nothing is added.
enum SmartSpacing {
    /// " " when `text` needs separating from what's before the cursor (`before`: its last characters, or nil when
    /// unknown), else "".
    static func prefix(before: String?, text: String) -> String {
        guard let last = before?.last, let first = text.first else { return "" }
        // After a space, a new line or an opening bracket or quote, the text continues as it is. A straight quote could
        // be opening or closing, so it's left alone.
        let closers: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "\u{201D}", "\u{2019}", "%", "\u{2026}", "\u{BB}"]
        guard !writtenWithoutSpaces(last), last.isLetter || last.isNumber || closers.contains(last) else { return "" }
        let openers: Set<Character> = ["(", "[", "{", "\u{201C}", "\u{2018}", "\"", "'", "$", "\u{20AC}", "\u{A3}", "#", "@",
                                       "\u{AB}", "\u{BF}", "\u{A1}"]
        guard !writtenWithoutSpaces(first), first.isLetter || first.isNumber || openers.contains(first) else { return "" }
        return " "
    }

    /// Chinese, Japanese, Thai, Lao, Khmer and Burmese put no space between words.
    private static func writtenWithoutSpaces(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first?.value else { return false }
        return (0x0E00...0x0EFF).contains(scalar) || (0x1000...0x109F).contains(scalar) || (0x1780...0x17FF).contains(scalar)
            || (0x3040...0x30FF).contains(scalar) || (0x3400...0x4DBF).contains(scalar) || (0x4E00...0x9FFF).contains(scalar)
            || (0x20000...0x2A6DF).contains(scalar)
    }
}

/// "Send it" (chat apps, off by default): a dictation that ends with "send it" as a sentence of its own is pasted
/// without those words, and Return is pressed. "I'll have Bob send it" is an ordinary sentence and sends nothing.
enum SendIt {
    /// The transcript without the closing "send it" ("" when that was all of it), or nil when it doesn't end that way.
    static func strip(_ transcript: String) -> String? {
        let pattern = #"^\s*(?:(.*[.!?\x{2026}])\s+)?send it[.!]?\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: transcript, range: NSRange(transcript.startIndex..., in: transcript)) else {
            return nil
        }
        guard let rest = Range(match.range(at: 1), in: transcript) else { return "" }
        return transcript[rest].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
