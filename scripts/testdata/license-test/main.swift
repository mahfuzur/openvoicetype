// The licence client over real HTTP, for scripts/test-license.sh: compiled together with the app's Licensing.swift and
// run against scripts/testdata/fake-polar. The state machine itself (trial, free, early supporter…) is checked without
// a network by `VoiceToText --logic-selftest`.
//
//   license-test <base URL of the fake service>
import Foundation

/// Licensing.swift logs through the app's AppLog; the test has no log.
enum AppLog { static func write(_ message: String) {} }

guard CommandLine.arguments.count > 1, let base = URL(string: CommandLine.arguments[1]) else {
    print("usage: license-test <base URL>")
    exit(2)
}

var passed = 0
var failed = 0
func check(_ name: String, _ ok: Bool) {
    print(ok ? "ok    \(name)" : "FAIL  \(name)")
    if ok { passed += 1 } else { failed += 1 }
}

/// Runs one call and keeps the main run loop going until it calls back (the client answers on the main queue).
func wait(_ body: (@escaping () -> Void) -> Void) {
    var done = false
    body { done = true }
    let deadline = Date().addingTimeInterval(30)
    while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    if !done { check("the call answered within 30 s", false) }
}

let api = PolarAPI(base: base, organizationID: "org-1")

wait { done in
    api.activate(key: "GOOD", label: "Test Mac") { result in
        check("activate: a good key", result == .success(LicenseActivation(id: "act-123", displayKey: "****-GOOD")))
        done()
    }
}
wait { done in
    api.activate(key: "FULL", label: "Test Mac") { result in
        if case .failure(.refused(let detail)) = result {
            check("activate: a key at its device limit is refused, with the service's reason", detail.contains("limit"))
        } else {
            check("activate: a key at its device limit is refused", false)
        }
        done()
    }
}
wait { done in
    api.activate(key: "NOPE", label: "Test Mac") { result in
        check("activate: an unknown key isn't found", result == .failure(.notFound))
        done()
    }
}
wait { done in
    api.validate(key: "GOOD", activationID: "act-123") { result in
        if case .success = result { check("validate: an active licence", true) } else { check("validate: an active licence", false) }
        done()
    }
}
wait { done in
    api.validate(key: "GOOD", activationID: "removed") { result in
        if case .failure(.notFound) = result {
            check("validate: a removed activation isn't found", true)
        } else {
            check("validate: a removed activation isn't found", false)
        }
        done()
    }
}
wait { done in
    api.deactivate(key: "GOOD", activationID: "act-123") { result in
        if case .success = result { check("deactivate", true) } else { check("deactivate", false) }
        done()
    }
}
wait { done in
    api.deactivate(key: "GOOD", activationID: "removed") { result in
        if case .success = result {
            check("deactivate: an activation that's already gone counts as done", true)
        } else {
            check("deactivate: an activation that's already gone counts as done", false)
        }
        done()
    }
}

// A wrong organization is the service's "validation error": nothing activates.
wait { done in
    PolarAPI(base: base, organizationID: "org-other").activate(key: "GOOD", label: "Test Mac") { result in
        check("activate: another organization's key isn't found", result == .failure(.notFound))
        done()
    }
}

// Nothing listens on port 9: the service is unreachable, which must never look like "no licence".
wait { done in
    PolarAPI(base: URL(string: "http://127.0.0.1:9")!, organizationID: "org-1")
        .validate(key: "GOOD", activationID: "act-123") { result in
            if case .failure(.unavailable) = result {
                check("an unreachable service is 'unavailable', not 'not found'", true)
            } else {
                check("an unreachable service is 'unavailable', not 'not found'", false)
            }
            done()
        }
}

// The manager over HTTP, with its store in memory (the real one is the Keychain).
let config = LicenseConfig(organizationID: "org-1", storeURL: URL(string: "https://example.com/buy")!, portalURL: nil,
                           apiBase: base, price: "")
let store = MemoryLicenseStore()
let manager = LicenseManager(config: config, store: store)
check("manager: a new install is on its trial", manager.state == .trial(daysLeft: LicenseConfig.trialDays))
wait { done in manager.activate("  GOOD\n", label: "Test Mac") { done() } }
check("manager: a key with spaces around it activates",
      manager.state == .licensed(displayKey: "****-GOOD") && store.string("key") == "GOOD" && store.string("activation") == "act-123")
wait { done in manager.deactivate { done() } }
check("manager: removing the key frees the seat and returns to the trial",
      manager.state == .trial(daysLeft: LicenseConfig.trialDays) && store.string("key") == nil && manager.notice?.isError == false)
wait { done in manager.activate("FULL", label: "Test Mac") { done() } }
check("manager: a key at its limit leaves the trial as it was",
      manager.state == .trial(daysLeft: LicenseConfig.trialDays) && manager.notice?.isError == true && store.string("key") == nil)

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
