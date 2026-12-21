import AppKit
import ApplicationServices

/// On-screen context (M5.5 C11), opt-in and off by default: the title of the window being dictated into and the text
/// around the cursor, read through Accessibility when recording starts. `dictate.sh` sends it to the online cleanup
/// engine as a spelling hint (a `<screen>` block), so a name is written the way it already is on screen.
///
/// Never a screenshot, the clipboard or a URL. Password fields, password managers and terminals are never read, and
/// the on-device engines (S1-mini, Apple's model) never get it.
enum ScreenContext {
    struct Snapshot: Equatable {
        var title = ""
        /// The text before the cursor (its last `maxBefore` characters), and after it (the first `maxAfter`).
        var before = ""
        var after = ""

        var isEmpty: Bool { [title, before, after].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
        var characters: Int { title.count + before.count + after.count }

        /// The JSON `dictate.sh` reads from `VTT_CONTEXT_FILE`.
        var payload: Data? {
            try? JSONSerialization.data(withJSONObject: ["title": title, "before": before, "after": after])
        }
    }

    static let maxTitle = 200
    static let maxBefore = 1_500
    static let maxAfter = 500

    /// Never read, whatever the settings say: terminals, whose "text field" is the whole scrollback, where tokens and
    /// keys get printed; Apple's password apps; and this app's own windows.
    static let builtInExclusions: Set<String> = SelectionReader.terminals.union([
        "com.apple.keychainaccess", "com.apple.passwords", "io.github.mahfuzur.openvoicetype",
    ])
    /// Password managers, matched by a word in the bundle ID: each ships under several IDs (direct download, App Store,
    /// older versions), and a list of exact IDs would miss some.
    static let excludedWords = ["1password", "onepassword", "bitwarden", "keepass", "dashlane", "lastpass", "enpass",
                                "proton.pass", "nordpass", "keeper", "roboform", "strongbox"]

    /// `custom` is the user's own list (bundle IDs, Settings → Cleanup).
    static func isExcluded(_ bundleID: String?, custom: Set<String>) -> Bool {
        // An app that can't be identified can't be checked against the lists.
        guard let id = bundleID?.lowercased(), !id.isEmpty else { return true }
        return builtInExclusions.contains(id) || excludedWords.contains { id.contains($0) }
            || custom.contains { $0.lowercased() == id }
    }

    /// Reads the context of the dictation's target, or nil when there is none to read (no Accessibility, a password
    /// field, an excluded app, or an app that says nothing). Call it off the main thread: each Accessibility call can
    /// take up to its 0.3 s timeout in an app that is busy.
    static func read(target: PasteTarget, excluded: Set<String>) -> Snapshot? {
        guard AXIsProcessTrusted(), target.pid != 0, !target.isSecure,
              !isExcluded(target.bundleID, custom: excluded) else { return nil }
        var snapshot = Snapshot(title: String((target.windowTitle ?? "").prefix(maxTitle)))
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        if let focused: AXUIElement = attribute(app, kAXFocusedUIElementAttribute),
           (attribute(focused, kAXSubroleAttribute) as String?) != (kAXSecureTextFieldSubrole as String),
           let selection = selectedRange(focused) {
            let text = around(focused, selection: selection)
            snapshot.before = text.before
            snapshot.after = text.after
        }
        return snapshot.isEmpty ? nil : snapshot
    }

    /// The text before and after the selection: asked for range by range, or cut from the whole value where the app
    /// doesn't answer that (and the value isn't huge).
    private static func around(_ element: AXUIElement, selection: CFRange) -> (before: String, after: String) {
        let total: Int? = attribute(element, kAXNumberOfCharactersAttribute)
        let start = max(0, selection.location - maxBefore)
        let end = selection.location + selection.length
        let afterLength = total.map { max(0, min(maxAfter, $0 - end)) } ?? maxAfter
        if let before = string(element, CFRange(location: start, length: selection.location - start)) {
            // Past the end of the text an app may refuse the range: then there is nothing after the cursor.
            return (before, afterLength > 0 ? string(element, CFRange(location: end, length: afterLength)) ?? "" : "")
        }
        guard (total ?? 0) <= 200_000, let value: String = attribute(element, kAXValueAttribute) else { return ("", "") }
        return slices(of: value, selection: NSRange(location: selection.location, length: selection.length))
    }

    /// The last `maxBefore` characters before `selection` and the first `maxAfter` after it, never cutting a character
    /// (an emoji, an accented letter) in half. Ranges count UTF-16 units, like Accessibility.
    static func slices(of value: String, selection: NSRange) -> (before: String, after: String) {
        let text = value as NSString
        guard selection.location >= 0, selection.length >= 0, selection.location + selection.length <= text.length else {
            return ("", "")
        }
        func whole(_ range: NSRange) -> String {
            guard range.length > 0 else { return "" }
            // Shrink to character boundaries: a range that starts or ends inside a character loses that character.
            var range = range
            let first = text.rangeOfComposedCharacterSequence(at: range.location)
            if first.location < range.location {
                let cut = first.location + first.length - range.location
                range = NSRange(location: range.location + cut, length: max(0, range.length - cut))
            }
            if range.length > 0 {
                let last = text.rangeOfComposedCharacterSequence(at: range.location + range.length - 1)
                if last.location + last.length > range.location + range.length {
                    range.length = max(0, last.location - range.location)
                }
            }
            return range.length > 0 ? text.substring(with: range) : ""
        }
        let start = max(0, selection.location - maxBefore)
        let end = selection.location + selection.length
        return (whole(NSRange(location: start, length: selection.location - start)),
                whole(NSRange(location: end, length: min(maxAfter, text.length - end))))
    }

    private static func string(_ element: AXUIElement, _ range: CFRange) -> String? {
        guard range.length > 0 else { return "" }
        var range = range
        guard let value = AXValueCreate(.cfRange, &range) else { return nil }
        var text: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         value, &text) == .success else { return nil }
        return text as? String
    }

    private static func selectedRange(_ element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        if T.self == AXUIElement.self {
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! T)
        }
        return value as? T
    }
}
