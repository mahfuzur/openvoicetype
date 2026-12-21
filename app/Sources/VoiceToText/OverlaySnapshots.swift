import AppKit
import SwiftUI

/// Renders every overlay state to PNG files (`VoiceToText --overlay-snapshots <dir>`),
/// for checking the design without a microphone or screen-recording permission.
enum OverlaySnapshots {
    @MainActor
    static func render(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let phases: [(String, OverlayModel.Phase, String?)] = [
            ("0-connecting", .connecting("AirPods Pro"), nil),
            ("0-mic-test", .micTest("MacBook Pro Microphone"), nil),
            ("1-recording", .recording, nil),
            ("2-transcribing", .transcribing, nil),
            ("3-polishing", .polishing(offline: false), nil),
            ("3-polishing-offline", .polishing(offline: true), nil),
            ("4-success", .success("Pasted"), nil),
            ("5-no-speech", .message("No speech detected", isError: false), nil),
            ("6-error", .message("Transcription failed", isError: true), nil),
            ("8-command-recording", .recording, "12 words selected"),
            ("8-command-editing", .editing("Editing"), nil),
            ("8-command-replaced", .success("Replaced · ⌘Z to undo"), nil),
            ("8-command-copied", .message("Selection changed: result copied. Press ⌘V", isError: false), nil),
        ]
        for (name, phase, chip) in phases {
            let model = OverlayModel()
            model.phase = phase
            model.chip = chip
            model.recordingStartedAt = Date().addingTimeInterval(-7)
            model.levels = (0..<OverlayModel.barCount).map { CGFloat(abs(sin(Double($0) / 2.2))) * 0.9 }
            let view = OverlayView(model: model)
                .frame(width: 560, height: 72)
                .background(Color(white: 0.93))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
            try? png.write(to: directory.appendingPathComponent("\(name).png"))
        }
        renderMenuBarIcons(to: directory.appendingPathComponent("7-menubar-icons.png"))
    }

    /// The menu-bar icon, idle and busy, on a dark and a light menu bar, drawn the way the menu bar draws them.
    private static func renderMenuBarIcons(to url: URL) {
        let cell: CGFloat = 36, scale: CGFloat = 4
        let size = NSSize(width: cell * 2, height: cell * 2)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let bars: [(NSAppearance.Name, NSColor, NSColor)] = [(.darkAqua, NSColor(white: 0.12, alpha: 1), .white),
                                                            (.aqua, NSColor(white: 0.93, alpha: 1), .black)]
        for (row, (name, background, foreground)) in bars.enumerated() {
            background.setFill()
            NSRect(x: 0, y: CGFloat(row) * cell, width: size.width, height: cell).fill()
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                for (column, active) in [false, true].enumerated() {
                    let icon = MenuBarIcon.image(active: active)
                    let target = NSRect(x: CGFloat(column) * cell + 9, y: CGFloat(row) * cell + 9, width: 18, height: 18)
                    guard icon.isTemplate else { icon.draw(in: target); continue }
                    NSImage(size: icon.size, flipped: false) { rect in // a template is tinted by the menu bar
                        icon.draw(in: rect)
                        foreground.set()
                        rect.fill(using: .sourceAtop)
                        return true
                    }.draw(in: target)
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// Renders each Settings pane and the setup window to PNG files (`VoiceToText --settings-snapshots <dir>`).
/// Forms use AppKit controls, which `ImageRenderer` can't draw, so each view is shown in an offscreen window.
enum SettingsSnapshots {
    static func render(to directory: URL, actions: AppActions, lastResult: LastResult, done: @escaping () -> Void) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let views: [(String, AnyView, CGSize)] = [
            ("settings-1-general", AnyView(GeneralPane(actions: actions)), CGSize(width: 600, height: 720)),
            ("settings-2-speech", AnyView(SpeechPane()), CGSize(width: 600, height: 400)),
            ("settings-3-cleanup", AnyView(CleanupPane(actions: actions)), CGSize(width: 600, height: 660)),
            ("settings-3b-cleanup-api", AnyView(Form { APIEndpointSection() }.formStyle(.grouped)),
             CGSize(width: 600, height: 340)),
            ("settings-4-dictionary", AnyView(DictionaryPane()), CGSize(width: 600, height: 540)),
            ("settings-4b-snippets", AnyView(DictionaryPane(snippets: SnippetsFile(url: nil, samples: [
                .init(trigger: "my address", text: "221B Baker Street\nLondon NW1 6XE"),
                .init(trigger: "meeting link", text: "https://example.com/meet/sherlock"),
                .init(trigger: "email signature", text: "Best regards,\nSherlock Holmes\n{date}"),
            ]))), CGSize(width: 600, height: 980)),
            ("settings-5-modes", AnyView(ModesPane()), CGSize(width: 600, height: 500)),
            ("settings-6-about", AnyView(AboutPane(actions: actions)), CGSize(width: 600, height: 600)),
            ("setup", AnyView(SetupView(actions: actions, lastResult: lastResult, close: {})), CGSize(width: 620, height: 760)),
        ] + mainWindowViews(actions: actions)
        var remaining = views[...]
        func next() {
            guard let (name, view, size) = remaining.popFirst() else { return done() }
            let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -4000, y: 0), size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            window.contentView = host
            window.orderFrontRegardless()
            // Let SwiftUI lay out and the Claude check finish before capturing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?
                        .write(to: directory.appendingPathComponent("\(name).png"))
                }
                window.orderOut(nil)
                next()
            }
        }
        next()
    }

    /// The main window in each state worth looking at: a used app on its trial, the empty first day, and the licence
    /// pane for a trial, an ended trial and a licence. Sample numbers and text, never the real ones.
    private static func mainWindowViews(actions: AppActions) -> [(String, AnyView, CGSize)] {
        let store = LicenseConfig(organizationID: "00000000-0000-4000-8000-000000000000",
                                  storeURL: URL(string: "https://example.com/buy")!,
                                  portalURL: URL(string: "https://example.com/portal"),
                                  apiBase: URL(string: "https://example.invalid")!, price: "$29")
        func license(_ values: [String: String], daysAgo: Int = 0) -> LicenseManager {
            var values = values
            values["firstSeen"] = String(Int(Date().addingTimeInterval(-Double(daysAgo) * 86_400).timeIntervalSince1970))
            return LicenseManager(config: store, store: MemoryLicenseStore(values))
        }
        let calendar = Calendar.current
        var days: [String: UsageStats.Day] = [:]
        let sample = [420, 0, 310, 980, 640, 0, 0, 1210, 760, 540, 890, 0, 1320, 470, 700, 250, 930, 610]
        for (back, words) in sample.enumerated() where words > 0 {
            let day = calendar.date(byAdding: .day, value: -back, to: Date())!
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            days[String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)] =
                UsageStats.Day(dictations: max(1, words / 45), words: words, seconds: Double(words) / 2.4)
        }
        let used = UsageStats(url: nil, days: days)
        let history = DictationHistory()
        let target = PasteTarget.capture()
        history.add(.init(date: Date().addingTimeInterval(-900), appName: "Mail", mode: .email,
                          raw: "hi sarah um the launch moved to thursday at 3 pm can you tell the design team",
                          cleaned: "Hi Sarah,\n\nThe launch has moved to Thursday at 3 PM. Can you tell the design team?",
                          guardReason: nil, target: target, wasPasted: true, showingRaw: false))
        history.add(.init(date: Date().addingTimeInterval(-120), appName: "Slack", mode: .chat,
                          raw: "ok so the build is green again i reverted the cache change",
                          cleaned: "The build is green again, I reverted the cache change",
                          guardReason: nil, target: target, wasPasted: true, showingRaw: false))
        func main(_ section: MainSection, _ license: LicenseManager, stats: UsageStats = used,
                  history: DictationHistory = history) -> AnyView {
            let navigation = MainNavigation()
            navigation.section = section
            return AnyView(MainView(navigation: navigation, actions: actions, history: history, stats: stats, license: license))
        }
        let size = CGSize(width: 900, height: 720)
        return [
            ("main-1-home", main(.home, license([:], daysAgo: 5)), size),
            ("main-1b-home-empty", main(.home, license([:]), stats: UsageStats(url: nil, days: [:]), history: DictationHistory()), size),
            ("main-2-history", main(.history, license([:], daysAgo: 5)), size),
            ("main-3-dictionary", main(.dictionary, license([:], daysAgo: 5)), size),
            ("main-4-license-trial", main(.license, license([:], daysAgo: 5)), size),
            ("main-5-license-free", main(.license, license([:], daysAgo: 30)), size),
            ("main-6-license-pro", main(.license, license(["key": "OVT-SAMPLE", "activation": "a", "displayKey": "****-7F3A"])), size),
        ]
    }
}
