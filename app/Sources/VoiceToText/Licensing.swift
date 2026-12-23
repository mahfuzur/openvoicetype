import Combine
import Foundation
import Security

/// The store a release build sells through, read from the bundle's Info.plist (`build-app.sh` writes the keys from
/// `OVT_POLAR_ORG`, `OVT_STORE_URL`, …). A build without them, which is every build from source, is a **community
/// build**: nothing is locked and nothing about licences is shown or sent.
///
/// What is sold (docs/plans/M8-paid-release.md, decided 2026-12-22): one payment of $29.99 for 3 Macs, a 14-day trial
/// that asks for no card, refunds within 14 days. The price and the 3 Macs are set on the Polar product; the numbers
/// here are only what the app says about them.
struct LicenseConfig: Equatable {
    /// The Polar organization the licence keys belong to. Not a secret: every client sends it.
    let organizationID: String
    /// The checkout page.
    let storeURL: URL
    /// Where a customer lists their keys and frees a device.
    let portalURL: URL?
    let apiBase: URL
    /// Shown on the buy button, e.g. "$29.99".
    let price: String
    /// People who used OpenVoiceType before it was sold keep everything, for good. This is where "before" ends: an
    /// install first set up before this moment counts (`OVT_EARLY_CUTOFF`, a day, taken as 00:00 UTC). Without it,
    /// every earlier install counts.
    var earlyCutoff: Date?

    static let trialDays = 14
    /// How many Macs one licence can be active on at a time (the activation limit of the Polar product).
    static let macs = 3
    /// How long after buying a refund is given, no questions asked.
    static let refundDays = 14
    /// A licence is checked again this long after the last successful check, when the Mac is online.
    static let revalidateAfter: TimeInterval = 7 * 86_400

    static let bundled: LicenseConfig? = {
        let info = Bundle.main.infoDictionary ?? [:]
        func value(_ key: String) -> String? {
            let text = (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
        guard let organization = value("OVTPolarOrganization"), let store = value("OVTStoreURL").flatMap(URL.init(string:))
        else { return nil }
        return LicenseConfig(organizationID: organization, storeURL: store,
                             portalURL: value("OVTPortalURL").flatMap(URL.init(string:)),
                             apiBase: value("OVTLicenseAPI").flatMap(URL.init(string:)) ?? URL(string: "https://api.polar.sh")!,
                             price: value("OVTPrice") ?? "", earlyCutoff: value("OVTEarlyCutoff").flatMap(day))
    }()

    /// "2027-02-01" as the start of that day in UTC, or nil for anything else, a day the month doesn't have included
    /// ("2027-02-30" would otherwise roll over into March).
    static func day(_ text: String) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, text.count == 10, let year = parts[0], let month = parts[1], let day = parts[2]
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == year && back.month == month && back.day == day ? date : nil
    }
}

/// When this Mac first ran OpenVoiceType, as far as the folders it leaves behind can tell: the earliest creation date
/// of the app's data, log and config folders. It decides whether an install is from before the paid release
/// (`LicenseConfig.earlyCutoff`). Only dates are read, never a file's contents.
enum InstallEvidence {
    static var places: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Library/Application Support/OpenVoiceType", "Library/Logs/voice-to-text", ".config/voice-to-text"]
            .map(home.appendingPathComponent)
    }

    static func firstUse(in places: [URL] = InstallEvidence.places) -> Date? {
        places.compactMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.creationDate] as? Date }.min()
    }

    /// When this Mac first ran OpenVoiceType, for the first launch of a store build: nil for a new install. Saved
    /// settings or a Whisper model mean it ran here before. Both are needed: setup saves `setupCompleted` only when
    /// "Done" is pressed, and it never opens when a model is already there (installed by the CLI, or after "Later").
    /// The folders say since when; with none left to date it by, the install gets the benefit of the doubt.
    static func earlierUse(settingsSaved: Bool, modelInstalled: Bool, in places: [URL] = InstallEvidence.places) -> Date? {
        guard settingsSaved || modelInstalled else { return nil }
        return firstUse(in: places) ?? .distantPast
    }

    /// The Whisper models' folder (`ModelCatalog.whisperDirectory`, spelled out because this file is also compiled
    /// on its own by scripts/test-license.sh).
    static var whisperDirectory: URL {
        places[0].appendingPathComponent("models/whisper")
    }

    /// A finished Whisper model is there (a download in progress has another extension).
    static func hasWhisperModel(in directory: URL = InstallEvidence.whisperDirectory) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.contains { $0.hasPrefix("ggml-") && $0.hasSuffix(".bin") }
    }
}

/// What needs OpenVoiceType Pro once the trial is over. Everything else stays free: dictation with Whisper or Apple's
/// engine, cleanup on this Mac, the dictionary, snippets, modes and your own styles for them, history, the swap key.
enum ProFeature: CaseIterable {
    /// Cleanup by Claude or an API endpoint.
    case aiCleanup
    /// Editing the selection by voice.
    case commandMode
    /// The window's title and the text around the cursor as a spelling hint for the online cleanup.
    case screenContext
}

enum LicenseState: Equatable {
    /// No store in this build: everything is unlocked.
    case community
    /// Installed before the paid release: Pro, for good.
    case earlyAdopter
    case trial(daysLeft: Int)
    /// The trial is over and there's no licence: the free features.
    case free
    case licensed(displayKey: String)

    var isPro: Bool { self != .free }

    /// A short label for the sidebar and the menu.
    var title: String {
        switch self {
        case .community: "Community build"
        case .earlyAdopter: "Pro · early supporter"
        case .trial(let days): days == 1 ? "Pro trial · last day" : "Pro trial · \(days) days left"
        case .free: "Free"
        case .licensed: "Pro"
        }
    }
}

/// Where the licence key, its activation and the trial's start are kept.
protocol LicenseStore: AnyObject {
    func string(_ name: String) -> String?
    func set(_ value: String?, for name: String)
}

/// The login Keychain: it survives a deleted preferences file, and only this app reads it without asking.
final class KeychainLicenseStore: LicenseStore {
    private let service = "OpenVoiceType licence"

    private func match(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name]
    }

    func string(_ name: String) -> String? {
        var query = match(name)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.isEmpty ? nil : text
    }

    func set(_ value: String?, for name: String) {
        SecItemDelete(match(name) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = match(name)
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrLabel as String] = "OpenVoiceType: \(name)"
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// For the developer modes (snapshots, self-tests): they must not read or change the real licence.
final class MemoryLicenseStore: LicenseStore {
    private var values: [String: String] = [:]
    init(_ values: [String: String] = [:]) { self.values = values }
    func string(_ name: String) -> String? { values[name] }
    func set(_ value: String?, for name: String) { values[name] = value }
}

enum LicenseError: Error, Equatable {
    /// The key doesn't exist, or was refunded, disabled or removed from this Mac.
    case notFound
    /// The key exists but can't take another activation (its device limit, or it was revoked).
    case refused(String)
    /// The service couldn't be reached, or answered with something unexpected. Never a reason to lock anything.
    case unavailable(String)

    var message: String {
        switch self {
        case .notFound:
            "That key wasn't found. Check it against your receipt email and try again."
        case .refused(let detail):
            "This key can't be activated on another Mac"
                + (detail.isEmpty ? "." : ": \(detail.prefix(140)).")
                + " A key works on \(LicenseConfig.macs) Macs at a time: if it's at its device limit, free a Mac in the "
                + "licence portal first."
        case .unavailable(let detail):
            "Couldn't reach the licence service (\(detail.prefix(120))). Nothing changed; try again in a moment."
        }
    }
}

struct LicenseActivation: Equatable {
    let id: String
    let displayKey: String
}

/// The three calls a licence needs. Polar's customer-portal endpoints take no token, so the app holds no secret.
protocol LicenseAPI {
    func activate(key: String, label: String, completion: @escaping (Result<LicenseActivation, LicenseError>) -> Void)
    func validate(key: String, activationID: String, completion: @escaping (Result<Void, LicenseError>) -> Void)
    func deactivate(key: String, activationID: String, completion: @escaping (Result<Void, LicenseError>) -> Void)
}

/// `POST <base>/v1/customer-portal/license-keys/{activate,validate,deactivate}` (Polar). What is sent: the key, the
/// organization ID, and for an activation a label for this Mac. Nothing about dictations, and nothing at all during
/// the trial or in a community build.
struct PolarAPI: LicenseAPI {
    let base: URL
    let organizationID: String
    var session = URLSession(configuration: .ephemeral)

    func activate(key: String, label: String, completion: @escaping (Result<LicenseActivation, LicenseError>) -> Void) {
        post("activate", ["key": key, "organization_id": organizationID, "label": label]) { status, json, failure in
            if let failure { return completion(.failure(.unavailable(failure))) }
            switch status {
            case 200:
                guard let id = json?["id"] as? String else { return completion(.failure(.unavailable("an unexpected answer"))) }
                let shown = (json?["license_key"] as? [String: Any])?["display_key"] as? String
                completion(.success(LicenseActivation(id: id, displayKey: shown ?? Self.masked(key))))
            case 403: completion(.failure(.refused(json?["detail"] as? String ?? "")))
            case 404, 422: completion(.failure(.notFound))
            default: completion(.failure(.unavailable("HTTP \(status)")))
            }
        }
    }

    func validate(key: String, activationID: String, completion: @escaping (Result<Void, LicenseError>) -> Void) {
        post("validate", ["key": key, "organization_id": organizationID, "activation_id": activationID]) { status, _, failure in
            if let failure { return completion(.failure(.unavailable(failure))) }
            switch status {
            case 200: completion(.success(()))
            case 404: completion(.failure(.notFound))
            default: completion(.failure(.unavailable("HTTP \(status)")))
            }
        }
    }

    func deactivate(key: String, activationID: String, completion: @escaping (Result<Void, LicenseError>) -> Void) {
        post("deactivate", ["key": key, "organization_id": organizationID, "activation_id": activationID]) { status, _, failure in
            if let failure { return completion(.failure(.unavailable(failure))) }
            switch status {
            case 204, 200, 404: completion(.success(())) // 404: already gone from the key, which is what was asked
            default: completion(.failure(.unavailable("HTTP \(status)")))
            }
        }
    }

    /// "****-1A2B": enough to tell two keys apart without showing one.
    static func masked(_ key: String) -> String { "****-" + key.suffix(4) }

    private func post(_ action: String, _ body: [String: Any],
                      completion: @escaping (_ status: Int, _ json: [String: Any]?, _ failure: String?) -> Void) {
        let url = base.appendingPathComponent("v1/customer-portal/license-keys/\(action)")
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        session.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            DispatchQueue.main.async {
                completion(status, json, error.map { $0.localizedDescription } ?? (status == 0 ? "no answer" : nil))
            }
        }.resume()
    }
}

/// The licence state of this copy: community build, trial, free or Pro. The app asks `isUnlocked` before a Pro feature;
/// the main window shows the state and activates or removes a key.
final class LicenseManager: ObservableObject {
    /// The real one: the bundled store and the Keychain. Developer modes get a store in memory instead, so a snapshot
    /// run can't start the trial or read the key on a maintainer's Mac.
    static let shared: LicenseManager = {
        let developerRun = CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
        // Read when the app starts, before setup could download a model on a new Mac.
        let earlierUse = InstallEvidence.earlierUse(
            settingsSaved: UserDefaults.standard.object(forKey: "setupCompleted") != nil,
            modelInstalled: InstallEvidence.hasWhisperModel())
        return LicenseManager(config: .bundled, store: developerRun ? MemoryLicenseStore() : KeychainLicenseStore(),
                              earlierUse: earlierUse)
    }()

    let config: LicenseConfig?
    @Published private(set) var state: LicenseState = .community
    @Published private(set) var busy = false
    /// The last activation's outcome, for the licence pane.
    @Published var notice: (text: String, isError: Bool)?

    private let store: LicenseStore
    private let api: LicenseAPI?
    private let now: () -> Date

    /// - Parameter earlierUse: when this Mac first ran OpenVoiceType, if it did before this copy's first launch (nil
    ///   for a new install). An install from before the store's cut-off date predates the paid release and keeps
    ///   everything, for good. It's decided once, at the first launch of a store build, and never looked at again.
    init(config: LicenseConfig?, store: LicenseStore, api: LicenseAPI? = nil, earlierUse: Date? = nil,
         now: @escaping () -> Date = Date.init) {
        self.config = config
        self.store = store
        self.now = now
        self.api = api ?? config.map { PolarAPI(base: $0.apiBase, organizationID: $0.organizationID) }
        if let config, store.string("firstSeen") == nil {
            store.set(Self.stamp(now()), for: "firstSeen")
            if Self.isEarly(earlierUse, cutoff: config.earlyCutoff) { store.set("1", for: "earlyAdopter") }
        }
        refresh()
    }

    /// An earlier install counts as "before the paid release" when it's older than the cut-off, or when the store
    /// names no cut-off.
    static func isEarly(_ earlierUse: Date?, cutoff: Date?) -> Bool {
        guard let earlierUse else { return false }
        guard let cutoff else { return true }
        return earlierUse < cutoff
    }

    func isUnlocked(_ feature: ProFeature) -> Bool { state.isPro }

    /// Works the state out again: a trial counts down while the app stays open.
    func refresh() {
        let next = currentState()
        if next != state { state = next }
    }

    private func currentState() -> LicenseState {
        guard config != nil else { return .community }
        if store.string("key") != nil, store.string("activation") != nil {
            return .licensed(displayKey: store.string("displayKey") ?? "")
        }
        if store.string("earlyAdopter") == "1" { return .earlyAdopter }
        let started = store.string("firstSeen").flatMap(Self.date) ?? now()
        // A clock set back must not lengthen the trial past its full length; one set forward just ends it.
        let used = max(0, Int(now().timeIntervalSince(started) / 86_400))
        let left = LicenseConfig.trialDays - used
        return left > 0 ? .trial(daysLeft: left) : .free
    }

    /// Activates a key on this Mac. The label is what the customer sees in the licence portal's device list.
    func activate(_ rawKey: String, label: String = LicenseManager.deviceLabel, completion: (() -> Void)? = nil) {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let api, !key.isEmpty, !busy else { completion?(); return }
        busy = true
        notice = nil
        api.activate(key: key, label: label) { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let activation):
                self.store.set(key, for: "key")
                self.store.set(activation.id, for: "activation")
                self.store.set(activation.displayKey, for: "displayKey")
                self.store.set(Self.stamp(self.now()), for: "validatedAt")
                self.notice = ("OpenVoiceType Pro is active on this Mac. Thank you!", false)
                AppLog.write("LICENSE activated")
            case .failure(let error):
                self.notice = (error.message, true)
                AppLog.write("LICENSE activation failed: \(Self.logName(error))")
            }
            self.refresh()
            completion?()
        }
    }

    /// Frees this Mac's seat so the key can be used on another one. The key is forgotten here either way; if the
    /// service couldn't be told, the notice says to free the seat in the portal.
    func deactivate(completion: (() -> Void)? = nil) {
        guard let api, let key = store.string("key"), let activation = store.string("activation"), !busy else {
            completion?()
            return
        }
        busy = true
        api.deactivate(key: key, activationID: activation) { [weak self] result in
            guard let self else { return }
            self.busy = false
            self.forgetKey()
            if case .failure = result {
                self.notice = ("The key was removed from this Mac, but the licence service couldn't be reached. "
                    + "Free this Mac's seat in the licence portal before using the key elsewhere.", true)
            } else {
                self.notice = ("The key was removed from this Mac. You can use it on another one now.", false)
            }
            AppLog.write("LICENSE deactivated")
            self.refresh()
            completion?()
        }
    }

    /// Asks the service whether the licence still stands, at most once every `revalidateAfter`. Only a clear "no"
    /// (a refund, or the seat was freed in the portal) removes it: being offline or a server error never does.
    func revalidateIfDue(completion: (() -> Void)? = nil) {
        guard let api, let key = store.string("key"), let activation = store.string("activation") else { completion?(); return }
        let last = store.string("validatedAt").flatMap(Self.date) ?? .distantPast
        guard now().timeIntervalSince(last) >= LicenseConfig.revalidateAfter else { completion?(); return }
        api.validate(key: key, activationID: activation) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.store.set(Self.stamp(self.now()), for: "validatedAt")
            case .failure(.notFound):
                self.forgetKey()
                self.notice = ("This licence is no longer active on this Mac (it was refunded, or this Mac was removed "
                    + "in the licence portal). Enter a key to use Pro again.", true)
                AppLog.write("LICENSE no longer valid")
                self.refresh()
            case .failure:
                break
            }
            completion?()
        }
    }

    private func forgetKey() {
        for name in ["key", "activation", "displayKey", "validatedAt"] { store.set(nil, for: name) }
    }

    /// "Sam's MacBook Pro": the Mac's own name, so its owner recognizes it in the portal's device list.
    static var deviceLabel: String { Host.current().localizedName ?? "Mac" }

    private static func stamp(_ date: Date) -> String { String(Int(date.timeIntervalSince1970)) }
    private static func date(_ stamp: String) -> Date? { Double(stamp).map(Date.init(timeIntervalSince1970:)) }
    private static func logName(_ error: LicenseError) -> String {
        switch error {
        case .notFound: "not-found"
        case .refused: "refused"
        case .unavailable: "unavailable"
        }
    }
}
