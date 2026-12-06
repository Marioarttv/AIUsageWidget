import AppKit
import Combine
import UsageCore

/// A credit account's latest reading and refresh state.
struct CreditState {
    var refreshing = false
    var lastAttempt = Date.distantPast
    /// A passing problem, such as no network; the last reading stays.
    var status: String?
}

/// Readings and the alert ledger, kept in `credits.json`, apart from `usage.json`.
private struct CreditCache: Codable {
    var snapshots: [String: CreditSnapshot] = [:]
    var ledger = CreditAlertLedger()
    /// Events that already happened, for the calendar.
    var history = EventHistory()
    init() {}
    /// Tolerates fields added later, so readings and the alert ledger survive updates.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        snapshots = try c.decodeIfPresent([String: CreditSnapshot].self, forKey: .snapshots) ?? [:]
        ledger = try c.decodeIfPresent(CreditAlertLedger.self, forKey: .ledger) ?? CreditAlertLedger()
        history = (try? c.decodeIfPresent(EventHistory.self, forKey: .history)) ?? EventHistory()
    }
}

/// The Subscriptions & Credits hub: the user's accounts, their readings, the timeline, and credit notifications.
@MainActor
final class SubscriptionsModel: ObservableObject {
    nonisolated static let accountsKey = "creditAccounts"
    @Published private(set) var accounts: [CreditAccount] = []
    @Published private(set) var states: [String: CreditState] = [:]
    /// Accounts with a key in the Keychain.
    @Published private(set) var keys: Set<String> = []
    @Published var settings: CreditAlertSettings {
        didSet { if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: "creditAlertSettings") } }
    }
    @Published var message: String?
    @Published private(set) var now = Date()
    private var unreadable: [Data] = []
    private var cache = CreditCache()
    private var pendingRefills: [CreditAlert] = []
    /// Alerts handed to macOS but not yet confirmed, so an overlapping check doesn't send them again.
    private var sending: Set<String> = []
    /// Bumped when an account's key changes: a reading started with the old key is dropped.
    private var generation: [String: Int] = [:]
    private var importing = false
    private let demo: Bool
    private weak var usage: UsageModel?
    private var cancellables = Set<AnyCancellable>()
    var onChange: (() -> Void)?

    init(usage: UsageModel, demo: Bool = false) {
        self.usage = usage
        self.demo = demo
        settings = UserDefaults.standard.data(forKey: "creditAlertSettings")
            .flatMap { try? JSONDecoder().decode(CreditAlertSettings.self, from: $0) } ?? CreditAlertSettings()
        if demo { applyDemo(); return }
        let loaded = CreditAccountStore.decode(UserDefaults.standard.data(forKey: Self.accountsKey))
        accounts = loaded.accounts; unreadable = loaded.unreadable
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: Self.cacheFile), let saved = try? decoder.decode(CreditCache.self, from: data) { cache = saved }
        keys = CreditKeychain.accountsWithKeys()
        usage.$now.sink { [weak self] in self?.now = $0 }.store(in: &cancellables)
        syncLinked()
    }

    /// What already happened, for the calendar.
    var pastEvents: [TimelineEvent] { cache.history.past }

    static var cacheFile: URL { UsageModel.dataDirectory.appendingPathComponent("credits.json") }
    static var exportFile: URL { UsageModel.dataDirectory.appendingPathComponent("subscriptions.json") }

    // MARK: Accounts

    private func saveAccounts() {
        guard !demo, let data = CreditAccountStore.encode(accounts, unreadable: unreadable) else { return }
        UserDefaults.standard.set(data, forKey: Self.accountsKey)
    }

    func save(_ account: CreditAccount) {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) { accounts[index] = account } else { accounts.append(account) }
        saveAccounts()
        changed()
    }

    func remove(_ account: CreditAccount) {
        accounts.removeAll { $0.id == account.id }
        CreditKeychain.delete(account: account.id)
        keys.remove(account.id)
        cache.snapshots[account.id] = nil
        states[account.id] = nil
        saveAccounts()
        evaluate()
        changed()
    }

    func setKey(_ key: String, for account: CreditAccount) {
        guard CreditKeychain.save(key, account: account.id) else {
            keys = CreditKeychain.accountsWithKeys()
            message = "Couldn't save the key in the Keychain"; return
        }
        keys.insert(account.id)
        cache.snapshots[account.id] = nil
        generation[account.id, default: 0] += 1
        // A read with the old key may still run: it is dropped on arrival, and this one starts as soon as it's done.
        states[account.id, default: CreditState()].lastAttempt = .distantPast
        if !state(account.id).refreshing { refresh(manual: true, only: account.id) }
    }

    func removeKey(for account: CreditAccount) {
        CreditKeychain.delete(account: account.id)
        keys.remove(account.id)
        generation[account.id, default: 0] += 1
        changed()
    }

    /// Claude, every tracked ChatGPT sign-in and Antigravity get an account by themselves, linked to their reading.
    func syncLinked() {
        guard let usage, !demo else { return }
        var added = false
        for source in usage.sources {
            switch source.provider {
            case .claude where !accounts.contains(where: { $0.service == .claude }):
                var a = CreditAccount(id: "linked-claude", service: .claude, label: "Claude")
                a.linkedSource = source.id; a.wantsPlanDate = true
                accounts.insert(a, at: 0); added = true
            case .antigravity where !accounts.contains(where: { $0.service == .antigravity }):
                var a = CreditAccount(id: "linked-antigravity", service: .antigravity, label: "Google AI")
                a.linkedSource = source.id; a.wantsPlanDate = true
                accounts.append(a); added = true
            case .codex:
                guard let account = usage.codexAccounts.first(where: { $0.source == source }), let id = account.accountID else { continue }
                let identity = CreditParser.identity(id)
                guard !accounts.contains(where: { $0.service == .codex && $0.identity == identity }) else { continue }
                var a = CreditAccount(id: "linked-codex-" + identity, service: .codex, label: account.name)
                a.linkedSource = source.id; a.identity = identity
                accounts.append(a); added = true
            default: continue
            }
        }
        if added { saveAccounts() }
    }

    /// The usage reading a linked account shows. A ChatGPT account follows its sign-in's account ID, not the source,
    /// so a different login in the same Codex folder never inherits its credits or dates.
    func source(of account: CreditAccount) -> UsageSource? {
        guard let usage else { return nil }
        switch account.service {
        case .claude: return .claude
        case .antigravity: return .antigravity
        case .codex:
            guard let identity = account.identity else { return nil }
            return usage.codexAccounts.first { $0.accountID.map(CreditParser.identity) == identity }?.source
        default: return nil
        }
    }
    func isLinked(_ account: CreditAccount) -> Bool { [.claude, .codex, .antigravity].contains(account.service) }

    func reportedPlanDate(for account: CreditAccount) -> Date? {
        guard let source = source(of: account) else { return nil }
        return usage?.reportedPlanDate(source)
    }

    func codexPlanOverride(for account: CreditAccount) -> String {
        guard account.service == .codex, let source = source(of: account) else { return "" }
        return usage?.codexPlanOverride(for: source) ?? ""
    }

    func setCodexPlanOverride(_ plan: String, for account: CreditAccount) {
        guard account.service == .codex, let source = source(of: account) else { return }
        let value = plan.trimmingCharacters(in: .whitespacesAndNewlines)
        usage?.setCodexPlanOverride(value.isEmpty ? nil : value, for: source)
        changed()
    }

    /// The renewal date, shared with the usage card for linked accounts so both always agree.
    func plan(of account: CreditAccount) -> (ManualPlanDate?, reported: Bool) {
        guard isLinked(account) else { return (account.plan, false) }
        guard let usage, let source = source(of: account) else { return (nil, false) }
        if let entry = usage.planDates[source.id] { return (entry, false) }
        if let paid = usage.reportedPlanDate(source) { return (ManualPlanDate(date: paid, cycle: .monthly), true) }
        return (nil, false)
    }
    func setPlan(_ plan: ManualPlanDate?, for account: CreditAccount) {
        if isLinked(account) {
            guard let usage, let source = source(of: account) else { return }
            usage.setPlanDate(source, plan)
        } else {
            guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
            accounts[index].plan = plan
            saveAccounts()
        }
        evaluate()
    }

    private func snapshot(of account: CreditAccount) -> CreditSnapshot? {
        guard isLinked(account) else { return cache.snapshots[account.id] }
        guard let usage else { return nil }
        guard let source = source(of: account), let reading = usage.services[source.id]?.snapshot else {
            return account.service == .codex && source(of: account) == nil
                ? CreditSnapshot(updatedAt: now, error: "This ChatGPT sign-in isn't tracked") : nil
        }
        var s = CreditSnapshot(updatedAt: reading.updatedAt)
        s.tier = usage.codexPlanOverride(for: source) ?? reading.plan?.capitalized
        if let credits = reading.credits, credits.hasCredits, !credits.unlimited, let balance = credits.balance {
            s.balances = [CreditBalance(unit: "credits", amount: balance, isMoney: false)]
        }
        return s
    }

    // MARK: Views

    var planner: SubscriptionPlanner { SubscriptionPlanner(now: now) }

    /// Every account, in use first, then by payer order, service and name.
    var views: [AccountView] {
        let order: [AccountGroup] = [.active, .spare, .retired]
        let planner = planner
        return accounts.map { account in
            let plan = plan(of: account)
            return planner.view(account, snapshot: snapshot(of: account), plan: plan.0, planReported: plan.reported,
                                hasKey: keys.contains(account.id))
        }.sorted { a, b in
            let ga = order.firstIndex(of: a.account.group)!, gb = order.firstIndex(of: b.account.group)!
            if ga != gb { return ga < gb }
            let ra = a.account.payerRank ?? Int.max, rb = b.account.payerRank ?? Int.max
            if ra != rb { return ra < rb }
            let sa = CreditService.allCases.firstIndex(of: a.account.service)!, sb = CreditService.allCases.firstIndex(of: b.account.service)!
            if sa != sb { return sa < sb }
            return a.account.label.localizedCaseInsensitiveCompare(b.account.label) == .orderedAscending
        }
    }
    var needsYou: [NeedsYou] { planner.needsYou(views, settings: settings) }
    func state(_ id: String) -> CreditState { states[id] ?? CreditState() }
    var refreshing: Bool { states.values.contains { $0.refreshing } }

    // MARK: Refresh

    /// Called after each usage refresh: reads keyed accounts at most every 30 minutes each.
    func usageRefreshed() {
        syncLinked()
        refresh(manual: false)
    }

    func refresh(manual: Bool, only: String? = nil) {
        guard !demo else { return }
        now = Date()
        let gap: TimeInterval = manual ? 10 : 1800
        let due = accounts.filter { a in
            a.service.readsKey && keys.contains(a.id) && (only == nil || only == a.id) && !state(a.id).refreshing
                && now.timeIntervalSince(state(a.id).lastAttempt) >= gap
        }
        guard !due.isEmpty else { evaluate(); return }
        for a in due { states[a.id, default: CreditState()].refreshing = true; states[a.id]!.lastAttempt = now }
        let started = Dictionary(uniqueKeysWithValues: due.map { ($0.id, generation[$0.id] ?? 0) })
        Task {
            await withTaskGroup(of: (CreditAccount, CreditFetch).self) { group in
                for account in due {
                    group.addTask {
                        let id = account.id
                        switch await Task.detached(priority: .utility, operation: { CreditKeychain.read(account: id) }).value {
                        case .key(let key): return (account, await CreditFetcher.fetch(account.service, key: key))
                        case .missing: return (account, .rejected("Couldn't read the key from the Keychain · paste it again"))
                        case .busy: return (account, .failed("The Keychain is busy · retrying later"))
                        }
                    }
                }
                for await (account, result) in group { apply(result, to: account, generation: started[account.id] ?? 0) }
            }
            evaluate()
        }
    }

    private func apply(_ result: CreditFetch, to account: CreditAccount, generation started: Int) {
        now = Date()
        // A removed account stays removed.
        guard let account = accounts.first(where: { $0.id == account.id }) else { states[account.id] = nil; return }
        states[account.id, default: CreditState()].refreshing = false
        // Read with a key that has since been replaced: read again with the new one.
        guard started == generation[account.id] ?? 0 else {
            if keys.contains(account.id) { refresh(manual: true, only: account.id) }
            return
        }
        switch result {
        case .reading(let snapshot):
            if settings.refillAlerts, let alert = planner.refilled(account, old: cache.snapshots[account.id], new: snapshot) {
                pendingRefills.append(alert)
            }
            cache.snapshots[account.id] = snapshot
            states[account.id]?.status = nil
            if let identity = snapshot.identity, var current = accounts.first(where: { $0.id == account.id }), current.identity != identity {
                current.identity = identity
                save(current)
            }
        case .rejected(let reason):
            cache.snapshots[account.id] = CreditSnapshot(updatedAt: now, error: reason)
            states[account.id]?.status = nil
        case .failed(let reason):
            states[account.id]?.status = reason
        }
        objectWillChange.send()
    }

    /// Works out alerts, sends the new ones, and saves the readings and the export.
    func evaluate() {
        guard !demo else { return }
        now = Date()
        let views = views
        pendingRefills.removeAll { $0.keepUntil <= now }
        var alerts = planner.alerts(views, settings: settings) + pendingRefills
        if let digest = planner.digest(views, settings: settings) { alerts.append(digest) }
        cache.ledger.prune(holding: planner.holding(views), now: now)
        cache.history.record(views.flatMap(\.events), accounts: Set(accounts.map(\.id)), now: now)
        let due = cache.ledger.due(alerts).filter { !sending.contains($0.id) }
        sending.formUnion(due.map(\.id))
        Task {
            if !due.isEmpty, let notifications = usage?.notifications {
                let sent = Set(await notifications.send(credit: due))
                cache.ledger.markSent(due.filter { sent.contains($0.id) })
                // Refill alerts aren't worked out again, so they wait here until macOS takes them.
                pendingRefills.removeAll { sent.contains($0.id) }
            }
            sending.subtract(due.map(\.id))
            saveCache()
            // Worked out again: readings or edits may have arrived while macOS took the notifications.
            export(self.views)
            changed()
        }
    }

    private func changed() {
        usage?.subscriptionsNeedYou = needsYou.count
        objectWillChange.send()
        onChange?()
    }

    private func saveCache() {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(cache) else { return }
        try? data.write(to: Self.cacheFile, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.cacheFile.path)
    }

    // MARK: Import

    /// Adds an ElevenLabs account for each key found in the chosen .env files. Keys of an account already listed
    /// (the same ElevenLabs user) aren't added twice; they fill in a missing key instead.
    func importEnvFiles() {
        let panel = NSOpenPanel()
        panel.title = "Import ElevenLabs Keys"
        panel.message = "Choose .env files with an ELEVENLABS_API_KEY line. Keys are saved in your Keychain only."
        panel.prompt = "Import"
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        var found: [(label: String, key: String)] = []
        for url in panel.urls {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let values = EnvFile.values(in: text, matching: EnvFile.isElevenLabsKey)
            for (index, key) in values.enumerated() where !found.contains(where: { $0.key == key }) {
                found.append((Self.label(for: url) + (values.count > 1 ? " \(index + 1)" : ""), key))
            }
        }
        guard !found.isEmpty else { message = "No ElevenLabs keys found in those files"; return }
        guard !importing else { message = "An import is still running"; return }
        importing = true
        message = "Checking \(found.count) key\(found.count == 1 ? "" : "s") with ElevenLabs…"
        Task { await importKeys(found); importing = false }
    }

    private func importKeys(_ found: [(label: String, key: String)]) async {
        var added = 0, duplicates = 0
        var seen: [String: String] = [:]
        // Keys already stored, to spot the same key again without asking ElevenLabs.
        for account in accounts where account.service == .elevenLabs && keys.contains(account.id) {
            let id = account.id
            if case .key(let key) = await Task.detached(operation: { CreditKeychain.read(account: id) }).value { seen[key] = id }
        }
        for item in found {
            if seen[item.key] != nil { duplicates += 1; continue }
            let identity = await CreditFetcher.identity(.elevenLabs, key: item.key)
            if let identity, let existing = accounts.first(where: { $0.service == .elevenLabs && $0.identity == identity }) {
                if !keys.contains(existing.id), CreditKeychain.save(item.key, account: existing.id) { keys.insert(existing.id) }
                seen[item.key] = existing.id
                duplicates += 1
                continue
            }
            var account = CreditAccount(service: .elevenLabs, label: item.label)
            account.identity = identity
            guard CreditKeychain.save(item.key, account: account.id) else { continue }
            keys.insert(account.id)
            seen[item.key] = account.id
            accounts.append(account)
            added += 1
        }
        saveAccounts()
        message = "Added \(added) ElevenLabs account\(added == 1 ? "" : "s")"
            + (duplicates > 0 ? "; \(duplicates) key\(duplicates == 1 ? " was" : "s were") already listed" : "")
        refresh(manual: true)
    }

    /// ".env.work.local" → "work"; ".env.local" or ".env" → the folder's name.
    static func label(for url: URL) -> String {
        let parts = url.lastPathComponent.split(separator: ".").map(String.init).filter { !["env", "local", ""].contains($0) }
        return parts.first ?? url.deletingLastPathComponent().lastPathComponent
    }

    // MARK: Export

    /// `subscriptions.json` for scripts and agents: every account's balances, dates and timeline, never a key.
    private func export(_ views: [AccountView]) {
        let iso = ISO8601DateFormatter()
        func date(_ d: Date?) -> Any { d.map { iso.string(from: $0) } ?? NSNull() }
        let accounts: [[String: Any]] = views.map { v in
            let a = v.account
            let plan = plan(of: a)
            var entry: [String: Any] = [
                "id": a.id, "label": a.label, "service": a.service.rawValue, "kind": a.kind.rawValue, "group": a.group.rawValue,
                "style": v.style.rawValue, "tag": v.tag, "unit": v.unit,
                "left": v.left ?? NSNull(), "limit": v.limit ?? NSNull(),
                "balances": v.balances.map { ["unit": $0.unit, "amount": $0.amount] },
                "updatedAt": date(v.snapshot?.updatedAt ?? v.balanceAsOf), "error": v.error ?? NSNull(),
                "lossAt": date(v.lossAt), "lossAmount": (v.lossAmount ?? (v.lossAt != nil ? v.left : nil)) ?? NSNull(),
                "lossReason": v.lossWhy ?? NSNull(),
                "cancelBefore": date(v.cancelNow), "ended": v.ended, "missing": v.missing, "notes": v.notes,
                "hasKey": keys.contains(a.id), "payerRank": a.payerRank ?? NSNull(),
            ]
            if let p = plan.0 {
                entry["plan"] = ["next": date(p.upcoming(now: now)), "cycle": p.cycle.rawValue, "reported": plan.reported,
                                 "price": a.price ?? NSNull(), "currency": a.currency]
            }
            if let s = v.snapshot, s.error == nil {
                entry["refillAt"] = date(s.refillAt); entry["endsAt"] = date(s.cancelAt)
                entry["nextInvoiceAt"] = date(s.invoiceAt); entry["nextInvoiceAmount"] = s.invoiceCents.map { Double($0) / 100 } ?? NSNull()
            }
            if let w = a.cancelWindow {
                entry["cancelWindow"] = ["opens": date(w.opens), "freeUntil": date(w.freeUntil), "costAfter": w.costAfter]
            }
            if !a.topUps.isEmpty {
                entry["topUps"] = a.topUps.map { ["amount": $0.amount, "purchased": date($0.purchased), "expires": date($0.expires)] }
            }
            return entry
        }
        let timeline: [[String: Any]] = planner.timeline(views).map { e in
            ["date": date(e.date), "accountId": e.accountID, "account": e.account, "service": e.service.rawValue,
             "kind": e.kind.rawValue, "title": e.title, "charge": e.charge ?? NSNull(), "atRisk": e.atRisk ?? NSNull(),
             "unit": e.unit ?? NSNull()]
        }
        let history: [[String: Any]] = cache.history.past.map { e in
            ["date": date(e.date), "accountId": e.accountID, "account": e.account, "service": e.service.rawValue,
             "kind": e.kind.rawValue, "title": e.title, "charge": e.charge ?? NSNull(), "unit": e.unit ?? NSNull()]
        }
        let root: [String: Any] = ["version": 1, "updatedAt": date(now), "accounts": accounts, "timeline": timeline, "history": history,
                                   "needsYou": needsYou.map { ["accountId": $0.accountID, "reason": $0.reason.rawValue, "text": $0.text] }]
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: Self.exportFile, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.exportFile.path)
    }

    // MARK: Command line

    /// `--import-credit-accounts <file>`: adds or replaces accounts by `id` from a JSON array (dates ISO 8601).
    nonisolated static func importAccounts(from url: URL) throws -> Int {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let incoming = try decoder.decode([CreditAccount].self, from: Data(contentsOf: url))
        var loaded = CreditAccountStore.decode(UserDefaults.standard.data(forKey: accountsKey))
        for account in incoming {
            if let index = loaded.accounts.firstIndex(where: { $0.id == account.id }) {
                // A key never follows its account to another service.
                if loaded.accounts[index].service != account.service { CreditKeychain.delete(account: account.id) }
                loaded.accounts[index] = account
            }
            else { loaded.accounts.append(account) }
        }
        guard let data = CreditAccountStore.encode(loaded.accounts, unreadable: loaded.unreadable) else { throw CocoaError(.fileWriteUnknown) }
        UserDefaults.standard.set(data, forKey: accountsKey)
        return incoming.count
    }
    /// `--list-credit-accounts`: ids, services, labels and whether a key is stored. Never the keys.
    nonisolated static func listAccounts() -> [[String: Any]] {
        let keys = CreditKeychain.accountsWithKeys()
        return CreditAccountStore.decode(UserDefaults.standard.data(forKey: accountsKey)).accounts.map {
            ["id": $0.id, "service": $0.service.rawValue, "label": $0.label, "group": $0.group.rawValue, "hasKey": keys.contains($0.id),
             "readsKey": $0.service.readsKey]
        }
    }
}

extension SubscriptionsModel {
    /// Fictional accounts for `--render-demo`.
    fileprivate func applyDemo() {
        let now = Date()
        self.now = now
        func at(_ days: Double) -> Date { now.addingTimeInterval(days * 86400) }
        func eleven(_ id: String, _ label: String, rank: Int?, used: Double, limit: Double, refill: Double, annual: Bool = false,
                    cancel: Double? = nil, invoice: Double? = nil, cents: Int = 0, discounted: Bool = false) {
            var a = CreditAccount(id: id, service: .elevenLabs, label: label); a.payerRank = rank
            if rank == nil { a.group = .spare }
            var s = CreditSnapshot(updatedAt: now.addingTimeInterval(-120))
            s.tier = "creator"; s.status = "active"; s.annual = annual; s.used = used; s.limit = limit; s.unit = "credits"
            s.refillAt = at(refill); s.cancelAt = cancel.map(at); s.invoiceAt = invoice.map(at); s.invoiceCents = cents
            s.discounted = discounted; s.currency = "USD"
            accounts.append(a); cache.snapshots[id] = s; keys.insert(id)
        }
        var claude = CreditAccount(id: "demo-claude", service: .claude, label: "Claude"); claude.plan = ManualPlanDate(date: at(12), cycle: .monthly)
        claude.price = 100
        accounts.append(claude)
        eleven("demo-ending", "Studio (one month)", rank: 1, used: 61_000, limit: 100_000, refill: 9, cancel: 9)
        eleven("demo-student", "Student", rank: 2, used: 22_000, limit: 100_000, refill: 4, invoice: 4, discounted: true)
        accounts[accounts.count - 1].cancelWindow = CancelWindow(opens: at(-2), freeUntil: at(29), costAfter: "$22 / month")
        eleven("demo-yearly", "Team (yearly)", rank: 3, used: 8_000, limit: 100_000, refill: 17, annual: true, invoice: 240, cents: 22_000)
        var venice = CreditAccount(id: "demo-venice", service: .venice, label: "Venice"); venice.lowBalance = 5
        var vs = CreditSnapshot(updatedAt: now.addingTimeInterval(-300))
        vs.balances = [CreditBalance(unit: "USD", amount: 3.4, isMoney: true), CreditBalance(unit: "bundled USD", amount: 41.2, isMoney: true)]
        vs.tier = "paid"
        accounts.append(venice); cache.snapshots[venice.id] = vs; keys.insert(venice.id)
        var api = CreditAccount(id: "demo-api", service: .claudeAPI, label: "Claude API")
        api.manualBalance = 18.5; api.balanceAsOf = at(-3)
        api.topUps = [TopUp(amount: 20, purchased: at(-340), expires: at(25)), TopUp(amount: 10, purchased: at(-30), expires: at(335))]
        accounts.append(api)
    }
}
