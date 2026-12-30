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
            ("settings-5-modes", AnyView(ModesPane()), CGSize(width: 600, height: 620)),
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
                                  apiBase: URL(string: "https://example.invalid")!, price: "$29.99")
        func license(_ values: [String: String], daysAgo: Int = 0) -> LicenseManager {
            var values = values
            values["firstSeen"] = String(Int(Date().addingTimeInterval(-Double(daysAgo) * 86_400).timeIntervalSince1970))
            return LicenseManager(config: store, store: MemoryLicenseStore(values))
        }
        let calendar = Calendar.current
        var days: [String: UsageStats.Day] = [:]
        // About seven months of use, made up but always the same: quieter weekends, a holiday, a few busy days.
        var seed: UInt64 = 42
        func next() -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33)
        }
        for back in 0..<210 {
            let day = calendar.date(byAdding: .day, value: -back, to: Date())!
            let weekend = calendar.isDateInWeekend(day)
            let roll = next() % 100
            guard back < 9 || (!(60..<72).contains(back) && roll >= (weekend ? 65 : 18)) else { continue }
            let words = (weekend ? 80 : 220) + next() % (roll > 92 ? 1_900 : weekend ? 420 : 980)
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            days[String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)] =
                UsageStats.Day(dictations: max(1, words / 45), words: words, seconds: Double(words) / 2.4)
        }
        let used = UsageStats(url: nil, days: days)
        let target = PasteTarget.capture()
        func samples(_ history: DictationHistory, days: Bool) {
            let rows: [(Double, String, DictationMode, String, String?)] = [
                (49.2, "Notes", .notes, "things for the offsite book the room order lunch and send the agenda by wednesday",
                 "Things for the offsite:\n- Book the room\n- Order lunch\n- Send the agenda by Wednesday"),
                (26.5, "Mail", .email, "hi sarah um the launch moved to thursday at 3 pm can you tell the design team",
                 "Hi Sarah,\n\nThe launch has moved to Thursday at 3 PM. Can you tell the design team?"),
                (25.1, "Terminal", .code, "git rebase onto origin main", nil),
                (3.4, "Safari", .default, "we have 12 users on the beta and i don't want to lose any of them",
                 "We have 12 users on the beta, and I don't want to lose any of them."),
                (0.25, "Mail", .email, "thanks for the quick turnaround the numbers look right to me",
                 "Thanks for the quick turnaround. The numbers look right to me."),
                (0.03, "Slack", .chat, "ok so the build is green again i reverted the cache change",
                 "The build is green again, I reverted the cache change"),
            ]
            for (hoursAgo, app, mode, raw, cleaned) in rows where days || hoursAgo < 1 {
                history.add(.init(date: Date().addingTimeInterval(-hoursAgo * 3_600), appName: app, mode: mode, raw: raw,
                                  cleaned: cleaned, guardReason: nil, target: target, wasPasted: true, showingRaw: cleaned == nil))
            }
        }
        let history = DictationHistory()
        samples(history, days: false)
        // A history that is kept, as the pane shows it. No file: nothing is written without a URL.
        let kept = DictationHistory(url: nil, retention: .month)
        samples(kept, days: true)
        func main(_ section: MainSection, _ license: LicenseManager, stats: UsageStats = used,
                  history: DictationHistory = history) -> AnyView {
            let navigation = MainNavigation()
            navigation.section = section
            return AnyView(MainView(navigation: navigation, actions: actions, history: history, stats: stats, license: license))
        }
        let size = CGSize(width: 940, height: 720)
        let community = LicenseManager(config: nil, store: MemoryLicenseStore())
        return [
            ("main-1-home", main(.home, license([:], daysAgo: 5)), size),
            ("main-1b-home-empty", main(.home, license([:]), stats: UsageStats(url: nil, days: [:]), history: DictationHistory()), size),
            ("main-2-history", main(.history, license([:], daysAgo: 5)), size),
            ("main-2b-history-kept", main(.history, license([:], daysAgo: 5), history: kept), size),
            ("main-3-dictionary", main(.dictionary, license([:], daysAgo: 5)), size),
            ("main-4-license-trial", main(.license, license([:], daysAgo: 5)), size),
            ("main-5-license-free", main(.license, license([:], daysAgo: 30)), size),
            ("main-6-license-pro", main(.license, license(["key": "OVT-SAMPLE", "activation": "a", "displayKey": "****-7F3A"])), size),
            ("main-7-general", main(.general, license([:], daysAgo: 5)), size),
            ("main-8-speech", main(.speech, license([:], daysAgo: 5)), size),
            ("main-9-cleanup", main(.cleanup, license([:], daysAgo: 5)), size),
            ("main-9b-cleanup-free", main(.cleanup, license([:], daysAgo: 30)), size),
            ("main-10-about", main(.about, license(["key": "OVT-SAMPLE", "activation": "a", "displayKey": "****-7F3A"])), size),
            // For the website and the README (docs/ARTWORK.md): a community build, so no licence card.
            ("site-home", main(.home, community), CGSize(width: 940, height: 860)),
            ("site-history", main(.history, community, history: kept), size),
        ]
    }
}
