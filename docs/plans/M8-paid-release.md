# M8: A Paid Release ("Buy once"), Detailed Plan

**Goal:** make OpenVoiceType something people can buy: a signed, notarized app with a 14-day trial and a one-time
licence, while the source stays MIT and a build from source stays fully unlocked. The model is VoiceInk's (open source
and sold), with two differences: nothing is ever added to the user's text, and dictation never stops working.

**Status legend:** ☐ to do · ◐ in progress · ☑ done

**Status: ◐ the decisions are settled and the app side is built (2026-12-22), on the branch `paid-release`.** The
Polar account, the Apple Developer account and the website are the maintainer's to set up ([§6](#6-launch-checklist)).
Until `OVT_POLAR_ORG`, `OVT_STORE_URL` and `OVT_EARLY_CUTOFF` are set at build time, every build is a community build
and behaves as before.

## 1. Decisions

Settled by the maintainer on 2026-12-22 (☑). Each is one constant or one build variable.

| # | Question | Decision | Where it's set |
|---|---|---|---|
| ☑ D1 | What is sold | **The ready-made app.** Source stays MIT; a build from source has everything unlocked and no licence code path runs. Buying pays for the work and gets the signed, notarized, updated app | `LicenseConfig.bundled` (nil without the build variables) |
| ☑ D2 | What Pro unlocks after the trial | **Cleanup by Claude or an API, Command Mode, and on-screen context.** Free forever: dictation, on-device cleanup (S1-mini, Apple Intelligence), the dictionary, **snippets**, modes and **your own mode styles**, history, swap, the stats | `ProFeature` in `Licensing.swift` |
| ☑ D3 | Trial | **14 days, everything unlocked, no card, no account, nothing sent anywhere** | `LicenseConfig.trialDays` |
| ☑ D4 | When the trial ends | The Pro features lock; cleanup moves to this Mac. The main window says so **once**. No nag text in dictations (VoiceInk prepends one), no blocked dictation | `announceTrialEnd`, `effectiveCleanupEngine` |
| ☑ D5 | Price | **$29.99 once, for 3 Macs**, every update included. **No launch discount.** (Settled as $29; the maintainer set $29.99 on the Polar product, 2026-12-22) | The Polar product; `OVT_PRICE` (default `$29.99`), `LicenseConfig.macs` |
| ☑ D6 | Payment and licence keys | **Polar**, on its **Starter plan** with an **individual account** (merchant of record: it handles VAT and sales tax, issues keys with a device limit, and its licence endpoints need no token) | `OVT_POLAR_ORG`, `OVT_STORE_URL`, `OVT_PORTAL_URL` |
| ☑ D7 | People who already use it | **They keep everything, for good** ("early supporter"), **up to a fixed cut-off date**: an install first set up before that day is never asked for a licence. An old free version installed after it gets the trial like anyone else. The day itself is chosen at release (L6) | `OVT_EARLY_CUTOFF`; `LicenseManager.isEarly`, `InstallEvidence` |
| ☑ D8 | Apple Developer Program ($99 a year) | **Needed before selling.** Reverses roadmap decision 3. A paid app can't ask buyers to go through Open Anyway. The maintainer enrols | `release.sh` already notarizes when the credentials exist |
| ☑ D9 | Refunds | **14 days**, no questions (what VoiceInk, Superwhisper and Spokenly offer). A refunded key stops working at the next weekly check | Polar settings; `LicenseConfig.refundDays` (the Pro pane's wording), `revalidateIfDue` |

**Why these Pro features.** The Claude cleanup is the measured difference (17/17 formatting cases against 8/17 on-device,
[README](../../README.md#how-well-it-works)) and Command Mode is the feature people ask competitors for. On-screen context
only ever works with Claude or the API, so it belongs with them. All three cost nothing to run, so a one-time price is
honest: there is no server bill to pass on. The free tier is still a complete offline dictation app, which is what
Superwhisper's free tier is.

**How "before the cut-off" is told (D7).** At the first launch of a store build, and only then:
- saved settings (`setupCompleted`) mean the app ran on this Mac before;
- the earliest creation date of `~/Library/Application Support/OpenVoiceType`, `~/Library/Logs/voice-to-text` and
  `~/.config/voice-to-text` says since when. Before `OVT_EARLY_CUTOFF` (00:00 UTC that day): early supporter.
- With settings but no folder left, the install gets the benefit of the doubt.

The answer is kept in the Keychain and not looked at again. A folder's date can be faked, as the check itself can be
removed from MIT source ([§7](#7-risks)); the date is there so that the old free DMGs don't stay a way to get Pro.

## 2. What the research found

Checked on 2026-12-22. ✅ = the vendor's own page or the app's public source; 🔍 = read from the app installed on this Mac
(strings and bundle layout only, with REA and `strings`; no code, prompts or assets were copied); 🟡 = third-party.

**Prices**

| App | Free | Paid | One-time | Trial |
|---|---|---|---|---|
| Wispr Flow | A weekly word limit | $15/mo, or $144/yr | none | 14 days |
| Superwhisper | Local dictation, 2 modes | $8.49/mo, $84.99/yr | **$249.99** | 3,000 Pro words |
| Typeless | A weekly word limit | $30/mo, or $144/yr | none | not stated |
| VoiceInk | none (trial only) | none | **$25 / $39 / $49** for 1 / 2 / 3 Macs | 7 days |
| Spokenly | Local dictation | $144/yr | **$39** (local features) | 14-day refund |
| MacWhisper | Yes | none | €64 | none |
| Aiko | none | none | $24 (App Store) | none |

Sources: [wisprflow.ai/pricing](https://wisprflow.ai/pricing), [superwhisper.com/pricing](https://superwhisper.com/pricing),
[typeless.com/pricing](https://www.typeless.com/pricing), [tryvoiceink.com/buy](https://tryvoiceink.com/buy),
[spokenly.app/pricing](https://spokenly.app/pricing), [macwhisper.com](https://www.macwhisper.com),
[sindresorhus.com/aiko](https://sindresorhus.com/aiko).

- One-time prices for a local-first Mac dictation app cluster at **$24–$49**. $29.99 for 3 Macs is under VoiceInk's $49 for the
  same three, and simpler than its four tiers.
- The subscription apps charge $144 a year because they pay for servers. OpenVoiceType has none: say that, without
  claiming anything about Claude's limits ([TERMS.md](../TERMS.md): "works with your own Claude Code").

**How VoiceInk sells GPL-3 code** ✅ (its source and [tryvoiceink.com](https://tryvoiceink.com))
- Polar licence keys, activated from the app against `api.polar.sh/v1/customer-portal/license-keys/*`; the key and the
  activation ID are kept in the Keychain. A 7-day trial; 14-day refunds; 1, 2, 3 or 10 Macs.
- After the trial every transcript gets "Your trial has ended…" prepended. We don't do that: it puts our text in the
  user's email.
- A local build (`make local`) is always licensed but gets no automatic updates. 7,430 stars, 200k+ downloads claimed.
- Wording: "Buy once. Own forever.", "No subscriptions, no recurring fees", "One-time payment, lifetime updates, 7-day free
  trial".

**Superwhisper** 🔍 (v2.18.3, native Swift: GRDB, Sparkle, Sentry, llama.cpp, the Argmax SDK)
- A licence key with its own API (`/license/activate`, `/license/validate`), a `superwhisper://license/` link that activates
  from the receipt email, an "Unlink this Mac" action, and a company licence.
- The free tier is real: "continue using Superwhisper's basic feature set for free, forever". Limits are by feature
  ("up to 2 modes on the free plan", Pro models) and the trial is counted in words, not days.
- A sidebar licence card, a trial card, and a paywall as its own window and as an onboarding step.
- Home shows words per minute and "Time saved by speaking instead of typing", from a local database.
- A Claude Code and Codex hook: the app pops up when a coding agent needs input. An idea for later, not for this milestone.

**Typeless** 🔍 (v2.16.0, Electron)
- Windows: a hub (main window), a floating bar, an onboarding flow with a "try it" playground, a sidebar, a login.
- It ships a chart library for stats, and has function names for remote history (`upsertRemoteHistoryRecordsToLocal`,
  `wipeCloudHistory`), while its help page says history is stored on the device. Which applies wasn't checked: don't
  build a claim on it.

**Selling outside the App Store**
- ✅ **Polar:** its free Starter plan has no monthly fee and takes 5% + 50¢ a sale (plus 1.5% on non-US cards), counted
  on the total including tax ([fees](https://polar.sh/docs/merchant-of-record/fees), read 2026-12-22). A refund doesn't
  return those fees, and a dispute costs $15. Payouts go through Stripe Connect to a local bank account in local
  currency; India, Pakistan, Sri Lanka and Bangladesh are on its list ([supported countries](https://polar.sh/docs/merchant-of-record/supported-countries)).
  **Check your own country and bank there before anything else.** New transactions are held 7 days.
- ✅ **Lemon Squeezy is closing** (no sign-ups since 2026-11-16, processing ends 2027-03-31). Its successor, Stripe Managed
  Payments, issues no licence keys and supports no South Asian seller country.
- ✅ **Gumroad** is the fallback: 10% + 50¢, licence keys with a use counter but no enforced device limit.
  **Paddle** has no licence keys in its current product.
- ✅ **Notarization:** since macOS 15 an un-notarized app can't be opened with Control-click; the user must go to System
  Settings. 🟡 On macOS 26 a quarantined ad-hoc-signed app is offered the Trash.

## 3. What makes it worth $29.99

The list a buyer sees, in this order (it's the Pro pane's and the website's copy):

1. **Clean text, not a transcript.** Claude fixes the punctuation, numbers, lists and self-corrections, and a check keeps
   every number and "not". Measured, with the cases published.
2. **Edit by voice.** Select text, say how to change it.
3. **No subscription and no account.** One payment; the AI runs on the Claude plan you already have.
4. **Private by construction.** Audio never leaves the Mac; history is in memory only unless you choose to keep it on
   the Mac; the stats are numbers only.
5. **Open source.** You can read every line, and build it yourself.

Not promised: unlimited use of Claude, speed on other Macs, or languages other than English (Whisper's model here is
English-only for now: say so on the buy page).

## 4. What's built

| | Part | Where |
|---|---|---|
| ☑ | **Licence states:** community build, early supporter, trial with days left, free, licensed | `Licensing.swift` (`LicenseManager`, `LicenseState`) |
| ☑ | **Early supporters by a cut-off date** (D7): decided once from the install's oldest folder date | `LicenseManager.isEarly`, `InstallEvidence`, `LicenseConfig.earlyCutoff` |
| ☑ | **Polar client:** activate, validate, deactivate; no token; 15 s timeout | `PolarAPI` |
| ☑ | **Storage** in the login Keychain (key, activation, first launch): survives a deleted preferences file | `KeychainLicenseStore` |
| ☑ | **Weekly check** of a licence. Only a clear "not found" removes it; offline or a server error never does | `revalidateIfDue` |
| ☑ | **Gates:** Command Mode refuses with a message; Claude/API cleanup falls to Apple Intelligence, else S1-mini, else none; on-screen context reads nothing. The chosen engine and the switch are kept, so a licence brings them back | `AppSettings.effectiveCleanupEngine`, `usesScreenContext`, `startCommand` |
| ☑ | **Main window:** Home (the counts and an activity calendar), History, Dictionary, Modes, the settings, Pro. The Pro pane says: $29.99 once for 3 Macs, no subscription or account, refund within 14 days | `MainWindow.swift` |
| ☑ | **Usage counts:** per-day numbers only, in `stats.json` (0600) | `UsageStats.swift` |
| ☑ | **Menu:** Open OpenVoiceType (⌘O), and the trial's days with Get Pro… | `AppDelegate.menuNeedsUpdate` |
| ☑ | **⌘V, ⌘C, ⌘A, ⌘Z and ⌘W in the app's windows** (an accessory app has no Edit menu, so a key couldn't be pasted) | `AppDelegate.editMenu` |
| ☑ | **Build variables** written into Info.plist. A store build needs `OVT_POLAR_ORG`, `OVT_STORE_URL` and `OVT_EARLY_CUTOFF` together, or the build stops; `release.yml` takes them from repository variables | `build-app.sh`, `release.yml` |
| ☑ | **Tests:** the licence and stats checks in `--logic-selftest` (the cut-off, the folder dates, all three Pro features locking); the HTTP client against a local fake of Polar's API (13 checks; the fake refuses a token or an unexpected field); snapshots of every pane and licence state, light and dark. CI runs the first two | `LogicSelfTest.swift`, `scripts/test-license.sh`, `scripts/testdata/fake-polar`, `--settings-snapshots` |

**What is sent, and when.** Nothing in a community build, during the trial, or in the free tier. Entering a key sends the
key, the organization ID and this Mac's name to Polar; a licensed copy sends the key and activation ID once a week. Never
anything about dictations. The Pro pane says so next to the key field.

**Not tested yet:** an activation against the real Polar (it needs the organization), and the store build in daily use.

## 5. Not in this milestone

- (Built since: a history you can choose to keep and search, free. See CLAUDE.md, "One window".)
- A `openvoicetype://license/<key>` link from the receipt email, a Homebrew cask.
- **Updates inside the app.** Today the app checks GitHub once a day and opens the release page; a buyer will expect it
  to update itself. Looked at on 2026-12-22 and left for after L5, because both ways depend on it:
  - **Sparkle** needs its own signing key (EdDSA) that only you should create and hold: losing it means no more
    updates, leaking it means someone else can ship one. It also adds a framework that `build-app.sh` would have to
    embed and sign by hand, an appcast file on the website, and a signing step in `release.yml`.
  - **Our own updater** (download the DMG, check that the app inside satisfies the running app's designated requirement,
    swap the bundle, relaunch) needs no new key. The open question is macOS's App Management protection: an app may
    replace another app's bundle without a prompt only when both carry the same Team ID, and the self-signed "Voice
    to Text Release" certificate has none. With a Developer ID (L5) this goes away.
  - Either way it installs code, so it wants a test with a real release on a second Mac before it ships.
- Team licences, an affiliate programme, student discounts (VoiceInk has all three; add them when there are buyers).
- The coding-agent hook seen in Superwhisper.

## 6. Launch checklist

In order. Each of these is yours to do or decide: accounts, money and public claims.

| | Step | Notes |
|---|---|---|
| ☑ L1 | Confirm the decisions in §1 | Done 2026-12-22. D2, D5 and D7 are the ones that are hard to change after launch |
| ☑ L2 | Polar: create the organization, finish payout onboarding with a local bank account | Done 2026-12-22: the organization `openvoicetype` is approved, identity verified, payout account connected |
| ☑ L3 | Polar: one product (named "OpenVoiceType"), one-time, **$29.99**, with a **licence key benefit**: activations on, **limit 3**, customer can deactivate | Without activations enabled, `activate` answers 403. The app says "3 Macs" (`LicenseConfig.macs`): keep the two the same |
| ☐ L4 | Try a purchase in Polar's sandbox | `OVT_LICENSE_API=https://sandbox-api.polar.sh` with the sandbox organization: activate, relaunch, remove, refund |
| ☐ L5 | Apple Developer Program; Developer ID certificate; notarization credentials in CI | Then `release.sh` signs and notarizes |
| ☐ L6 | Set the repository variables `OVT_POLAR_ORG`, `OVT_STORE_URL`, `OVT_EARLY_CUTOFF` (and `OVT_PORTAL_URL`; `OVT_PRICE` only if it isn't $29.99) | Not secrets. `release.yml` already passes them on; the next tag after they're set is the first store build. **`OVT_EARLY_CUTOFF` is the day D7's "before" ends** (`YYYY-MM-DD`, 00:00 UTC): the release day is the natural choice, and it must not change afterwards |
| ☐ L7 | Website: a Pricing section and a Buy button; Download starts the trial | Change the README with it (they repeat each other) |
| ☐ L8 | Privacy text: "No servers of ours" stays true; add what activation sends | README, `docs/index.html`, GUIDE |
| ☐ L9 | Terms and refund policy pages (14 days, no questions); a support email | Polar requires both. The Pro pane already says "Refund within 14 days" |
| ☐ L10 | README: remove "Early software… isn't notarized"; say what's free and what's Pro; change the repo description ("Free, open-source…") | |
| ☐ L11 | Check S1-mini's licence for use in a paid app | Apache 2.0 plus a naming clause; the app downloads the model, it doesn't bundle it. Read the clause again before launch |
| ☐ L12 | The demo GIF (open item 3) and three screenshots of the main window | A paid page needs to show the product |
| ☐ L13 | Release v1.0.0 | The first store build; older installs become early supporters |
| ☐ L14 | Decide how the app updates itself (see §5), once L5 has given the app a Team ID | Until then: the daily check and the release page |

## 7. Risks

| Risk | What we do |
|---|---|
| Anyone can remove the check from MIT source | Accepted, as VoiceInk accepts it. People pay for the signed app, updates and the work, not for a lock |
| Anthropic changes how `claude -p` may be used | The paid feature would lose its main engine. The API engine is also Pro, and on-device cleanup is free; say "works with your own Claude Code" and never sell Claude usage |
| Charging turns away the first users | Early supporters keep everything; the free tier is a whole app; the trial is long and asks for nothing |
| A refund dispute or a payout problem | A merchant of record handles tax and chargebacks; the 7-day hold means money arrives late, not never |
| Licence service down | Activation fails with a clear message; nothing already licensed ever locks |

## 8. Numbers to aim for

Not a forecast: VoiceInk claims 200k+ downloads, and OpenVoiceType's latest release has 9. At $29.99 on the Starter plan,
Polar keeps $2.00 a sale on a US card and about $2.45 on any other (more where tax is added to the total, and before
payout fees), so 100 sales is about $2,750 to $2,800. A refund costs that fee. The first goal is **10 paying strangers**: it proves the page, the
trial and the activation all work. What moves that number is the demo and where it's posted, not the licence code.
