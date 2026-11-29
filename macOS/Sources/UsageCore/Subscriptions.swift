import Foundation
import CryptoKit

/// A service whose plan or prepaid credits the Subscriptions view follows.
public enum CreditService: String, Codable, CaseIterable, Identifiable {
    /// Read by the widget's existing usage readers; these accounts are linked to a `UsageSource`.
    case claude, codex, antigravity
    /// Prepaid API credits entered by hand (the Console has no balance API for a normal key).
    case claudeAPI
    /// Read with an API key the user stores in the Keychain.
    case elevenLabs, venice, atlasCloud
    case other
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "ChatGPT / Codex"
        case .antigravity: return "Google AI / Antigravity"
        case .claudeAPI: return "Claude API"
        case .elevenLabs: return "ElevenLabs"
        case .venice: return "Venice"
        case .atlasCloud: return "Atlas Cloud"
        case .other: return "Other"
        }
    }
    /// Whether the account is read live with an API key kept in the Keychain.
    public var readsKey: Bool { self == .elevenLabs || self == .venice || self == .atlasCloud }
    /// What kind of key to paste, shown in the editor.
    public var keyHint: String {
        switch self {
        case .elevenLabs: return "ElevenLabs API key (with User read access)"
        case .venice: return "Venice API key (an inference key is enough)"
        case .atlasCloud: return "Atlas Cloud API key (apikey-…, with balance read permission)"
        default: return ""
        }
    }
    /// Where the user manages billing.
    public var billingURL: URL? {
        switch self {
        case .claude: return URL(string: "https://claude.ai/settings/billing")
        case .codex: return URL(string: "https://chatgpt.com/codex/settings/usage")
        case .antigravity: return URL(string: "https://one.google.com/settings")
        case .claudeAPI: return URL(string: "https://console.anthropic.com/settings/billing")
        case .elevenLabs: return URL(string: "https://elevenlabs.io/app/subscription")
        case .venice: return URL(string: "https://venice.ai/settings/api")
        case .atlasCloud: return URL(string: "https://www.atlascloud.ai/console/billing")
        case .other: return nil
        }
    }
    /// The services a user adds by hand; Claude, Codex and Antigravity appear by themselves.
    public static let addable: [CreditService] = [.elevenLabs, .venice, .atlasCloud, .claudeAPI, .other]
    public var defaultKind: CreditKind {
        switch self {
        case .claude, .codex, .antigravity: return .limitPlan
        case .elevenLabs: return .refillPlan
        case .claudeAPI, .venice, .atlasCloud: return .prepaid
        case .other: return .prepaid
        }
    }
}

public enum CreditKind: String, Codable, CaseIterable {
    /// A subscription with usage limits and a renewal date.
    case limitPlan
    /// A subscription whose credits refill each period (ElevenLabs).
    case refillPlan
    /// A prepaid balance, possibly with expiring top-ups.
    case prepaid
    public var title: String {
        switch self {
        case .limitPlan: return "Plan with usage limits"
        case .refillPlan: return "Plan with credits that refill"
        case .prepaid: return "Prepaid balance"
        }
    }
}

/// Where an account sits in the Subscriptions view.
public enum AccountGroup: String, Codable, CaseIterable {
    /// In use; `payerRank` orders who pays first.
    case active
    /// Kept but not in the payer order, such as a free plan.
    case spare
    /// Drained or out of use; shown last and never alerts.
    case retired
    public var title: String {
        switch self {
        case .active: return "In use"
        case .spare: return "Not in the payer order"
        case .retired: return "Drained or out of use"
        }
    }
}

/// A free period that has to be cancelled in time, such as a student plan: cancelling inside the window keeps it free
/// until `freeUntil`; otherwise `costAfter` is charged from then on.
public struct CancelWindow: Codable, Equatable {
    public var opens: Date
    /// The free period ends here; cancel strictly before.
    public var freeUntil: Date
    /// What it costs once the free period ends, e.g. "$22 / month".
    public var costAfter: String
    public init(opens: Date, freeUntil: Date, costAfter: String) {
        self.opens = opens; self.freeUntil = freeUntil; self.costAfter = costAfter
    }
}

/// Prepaid credit bought on one day, valid until `expires`.
public struct TopUp: Codable, Equatable, Identifiable {
    public var id: String
    public var amount: Double
    public var purchased: Date
    public var expires: Date
    public init(id: String = UUID().uuidString, amount: Double, purchased: Date, expires: Date) {
        self.id = id; self.amount = amount; self.purchased = purchased; self.expires = expires
    }
    /// Purchased API credit usually lasts a year.
    public static func oneYear(amount: Double, purchased: Date, calendar: Calendar = .current) -> TopUp {
        TopUp(amount: amount, purchased: purchased, expires: calendar.date(byAdding: .year, value: 1, to: purchased) ?? purchased)
    }
}

/// One subscription or credit account, as the user set it up. Never holds an API key: that lives in the Keychain
/// under the account's `id`.
public struct CreditAccount: Codable, Equatable, Identifiable {
    public var id: String
    public var service: CreditService
    public var label: String
    public var kind: CreditKind
    public var group: AccountGroup = .active
    /// 1 pays first. nil: not in the payer order.
    public var payerRank: Int?
    /// The `UsageSource.id` whose readings this account shows (Claude, a ChatGPT sign-in, Antigravity).
    public var linkedSource: String?
    /// Renewal or end date entered by hand. Linked accounts keep theirs with the usage card's date instead.
    public var plan: ManualPlanDate?
    /// What a renewal charges, in `currency`.
    public var price: Double?
    public var currency: String = "USD"
    public var cancelWindow: CancelWindow?
    /// A balance entered by hand, for services without a balance API.
    public var manualBalance: Double?
    public var balanceAsOf: Date?
    /// The unit of `manualBalance`, e.g. "USD" or "credits".
    public var balanceUnit: String?
    /// When the whole balance expires, e.g. prepaid credits valid until a fixed day.
    public var balanceExpires: Date?
    public var topUps: [TopUp] = []
    /// Warn when a money balance drops below this.
    public var lowBalance: Double?
    /// A hash of the service's own account ID, to recognise two keys of the same account.
    public var identity: String?
    /// Shows "needs a date" until a renewal or end date is known.
    public var wantsPlanDate = false
    public var notes: String?

    public init(id: String = UUID().uuidString, service: CreditService, label: String, kind: CreditKind? = nil) {
        self.id = id; self.service = service; self.label = label; self.kind = kind ?? service.defaultKind
    }

    private enum CodingKeys: String, CodingKey {
        case id, service, label, kind, group, payerRank, linkedSource, plan, price, currency, cancelWindow, manualBalance,
             balanceAsOf, balanceUnit, balanceExpires, topUps, lowBalance, identity, wantsPlanDate, notes
    }
    /// Tolerates fields added later, so saved accounts survive updates.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        service = (try? c.decode(CreditService.self, forKey: .service)) ?? .other
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? service.title
        kind = (try? c.decode(CreditKind.self, forKey: .kind)) ?? service.defaultKind
        group = (try? c.decode(AccountGroup.self, forKey: .group)) ?? .active
        payerRank = try c.decodeIfPresent(Int.self, forKey: .payerRank)
        linkedSource = try c.decodeIfPresent(String.self, forKey: .linkedSource)
        plan = try c.decodeIfPresent(ManualPlanDate.self, forKey: .plan)
        price = try c.decodeIfPresent(Double.self, forKey: .price)
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? "USD"
        cancelWindow = try c.decodeIfPresent(CancelWindow.self, forKey: .cancelWindow)
        manualBalance = try c.decodeIfPresent(Double.self, forKey: .manualBalance)
        balanceAsOf = try c.decodeIfPresent(Date.self, forKey: .balanceAsOf)
        balanceUnit = try c.decodeIfPresent(String.self, forKey: .balanceUnit)
        balanceExpires = try c.decodeIfPresent(Date.self, forKey: .balanceExpires)
        topUps = try c.decodeIfPresent([TopUp].self, forKey: .topUps) ?? []
        lowBalance = try c.decodeIfPresent(Double.self, forKey: .lowBalance)
        identity = try c.decodeIfPresent(String.self, forKey: .identity)
        wantsPlanDate = try c.decodeIfPresent(Bool.self, forKey: .wantsPlanDate) ?? false
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
    }
}

/// An amount in one unit: "USD", "DIEM", "credits", or "bundled USD".
public struct CreditBalance: Codable, Equatable {
    public var unit: String
    public var amount: Double
    /// Counts as money (USD) for totals and low-balance warnings.
    public var isMoney: Bool
    public init(unit: String, amount: Double, isMoney: Bool) { self.unit = unit; self.amount = amount; self.isMoney = isMoney }
}

/// What a service reported about one account at one moment.
public struct CreditSnapshot: Codable, Equatable {
    public var updatedAt: Date
    /// Why the reading failed, e.g. "Key rejected (401)". Other fields are then empty.
    public var error: String?
    public var balances: [CreditBalance] = []
    /// A refill plan's quota, in `unit`.
    public var used: Double?
    public var limit: Double?
    public var unit: String?
    public var tier: String?
    public var status: String?
    /// Billed yearly rather than monthly.
    public var annual = false
    public var refillAt: Date?
    /// A cancellation the service has scheduled: the plan ends then.
    public var cancelAt: Date?
    /// Another scheduled change, such as a downgrade.
    public var pendingChange: String?
    public var invoiceAt: Date?
    public var invoiceCents: Int?
    public var currency: String?
    /// The next invoice carries a discount (a free or discounted period).
    public var discounted = false
    public var voiceSlotsUsed: Int?
    public var voiceSlotLimit: Int?
    /// A hash of the service's own account ID.
    public var identity: String?
    /// When a daily allowance (Venice DIEM) starts over.
    public var epochResetsAt: Date?
    /// Money held back for running requests.
    public var frozen: Double?
    /// Promotional credit included in the balance, which may expire sooner than purchased credit.
    public var bonus: Double?
    public init(updatedAt: Date, error: String? = nil) { self.updatedAt = updatedAt; self.error = error }

    /// Credits left of a refill plan's quota.
    public var left: Double? { limit.map { max(0, $0 - (used ?? 0)) } }
    /// Money across balances, such as Venice's USD and bundled credits.
    public var money: Double? {
        let values = balances.filter(\.isMoney).map(\.amount)
        return values.isEmpty ? nil : values.reduce(0, +)
    }
}

/// Turns each service's response into a `CreditSnapshot`.
public enum CreditParser {
    public enum Failure: Error { case invalid }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.invalid }
        return root
    }
    private static func number(_ value: Any?) -> Double? {
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite { return n.doubleValue }
        if let s = value as? String, let d = Double(s.trimmingCharacters(in: .whitespaces)), d.isFinite { return d }
        return nil
    }
    private static func unix(_ value: Any?) -> Date? {
        number(value).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
    }
    private static func iso(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
    /// A short hash of a service's account ID: enough to match two keys of one account, without storing the ID.
    public static func identity(_ raw: String) -> String {
        SHA256.hash(data: Data(raw.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// ElevenLabs `GET /v1/user/subscription`, and optionally `GET /v1/user` for the account's identity.
    public static func elevenLabs(subscription data: Data, user: Data? = nil, now: Date) throws -> CreditSnapshot {
        let s = try object(data)
        guard s["character_limit"] != nil || s["tier"] != nil else { throw Failure.invalid }
        var snapshot = CreditSnapshot(updatedAt: now)
        snapshot.tier = s["tier"] as? String
        snapshot.status = s["status"] as? String
        snapshot.annual = (s["billing_period"] as? String) == "annual_period"
        snapshot.used = number(s["character_count"])
        snapshot.limit = number(s["character_limit"])
        snapshot.unit = "credits"
        snapshot.refillAt = unix(s["next_character_count_reset_unix"])
        if let change = s["pending_change"] as? [String: Any], let kind = change["kind"] as? String {
            if kind == "cancellation" { snapshot.cancelAt = unix(change["timestamp_seconds"]) }
            else { snapshot.pendingChange = kind.replacingOccurrences(of: "_", with: " ") }
        }
        if let invoice = s["next_invoice"] as? [String: Any] {
            snapshot.invoiceAt = unix(invoice["next_payment_attempt_unix"])
            snapshot.invoiceCents = number(invoice["amount_due_cents"]).map { Int($0.rounded()) }
            snapshot.discounted = !((invoice["discounts"] as? [Any]) ?? []).isEmpty
                || number(invoice["discount_percent_off"]) != nil || number(invoice["discount_amount_off"]) != nil
        }
        snapshot.currency = (s["currency"] as? String)?.uppercased()
        snapshot.voiceSlotsUsed = number(s["voice_slots_used"]).map { Int($0) }
        snapshot.voiceSlotLimit = number(s["voice_limit"]).map { Int($0) }
        if let user, let u = try? object(user), let id = u["user_id"] as? String, !id.isEmpty { snapshot.identity = identity(id) }
        return snapshot
    }

    /// Venice `GET /api/v1/api_keys/rate_limits`: balances in USD, DIEM and bundled credits (USD-denominated).
    public static func venice(_ data: Data, now: Date) throws -> CreditSnapshot {
        guard let d = try object(data)["data"] as? [String: Any], let b = d["balances"] as? [String: Any] else { throw Failure.invalid }
        var snapshot = CreditSnapshot(updatedAt: now)
        if let usd = number(b["USD"]) { snapshot.balances.append(CreditBalance(unit: "USD", amount: usd, isMoney: true)) }
        if let bundled = number(b["BUNDLED_CREDITS"]) {
            snapshot.balances.append(CreditBalance(unit: "bundled USD", amount: bundled, isMoney: true))
        }
        if let diem = number(b["DIEM"]) { snapshot.balances.append(CreditBalance(unit: "DIEM", amount: diem, isMoney: false)) }
        snapshot.tier = (d["apiTier"] as? [String: Any])?["id"] as? String
        snapshot.epochResetsAt = iso(d["nextEpochBegins"])
        snapshot.currency = "USD"
        return snapshot
    }

    /// Atlas Cloud `GET /public/v1/balance`: money objects `{value, currency}` for available, cash, bonus and frozen.
    public static func atlasCloud(_ data: Data, now: Date) throws -> CreditSnapshot {
        let root = try object(data)
        func money(_ key: String) -> Double? { number((root[key] as? [String: Any])?["value"]) }
        guard let available = money("available") else { throw Failure.invalid }
        var snapshot = CreditSnapshot(updatedAt: now)
        snapshot.balances.append(CreditBalance(unit: "USD", amount: available, isMoney: true))
        snapshot.frozen = money("frozen")
        snapshot.bonus = money("bonus").flatMap { $0 > 0 ? $0 : nil }
        snapshot.currency = ((root["available"] as? [String: Any])?["currency"] as? String)?.uppercased() ?? "USD"
        return snapshot
    }

    /// A ChatGPT sign-in's prepaid Codex credits, from `account/rateLimits/read`.
    public static func codexCredits(_ data: Data) -> CodexCredits? {
        guard let root = try? object(data) else { return nil }
        var buckets: [[String: Any]] = []
        if let main = root["rateLimits"] as? [String: Any] { buckets.append(main) }
        if let all = root["rateLimitsByLimitId"] as? [String: Any] { buckets += all.values.compactMap { $0 as? [String: Any] } }
        for bucket in buckets {
            guard let credits = bucket["credits"] as? [String: Any] else { continue }
            let has = credits["hasCredits"] as? Bool ?? false
            let unlimited = credits["unlimited"] as? Bool ?? false
            return CodexCredits(hasCredits: has, unlimited: unlimited, balance: number(credits["balance"]))
        }
        return nil
    }
}

/// Prepaid Codex credits on a ChatGPT plan.
public struct CodexCredits: Codable, Equatable {
    public var hasCredits: Bool
    public var unlimited: Bool
    public var balance: Double?
    public init(hasCredits: Bool, unlimited: Bool, balance: Double?) {
        self.hasCredits = hasCredits; self.unlimited = unlimited; self.balance = balance
    }
}

/// Reads API keys from `.env` files.
public enum EnvFile {
    /// The values of `NAME=value` lines whose name passes `matching`, in file order, without duplicates. Accepts
    /// `export`, quotes and trailing comments.
    public static func values(in text: String, matching: (String) -> Bool) -> [String] {
        var found: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), line.contains("=") else { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let split = line.firstIndex(of: "=") else { continue }
            let name = line[..<split].trimmingCharacters(in: .whitespaces)
            guard matching(name) else { continue }
            var value = line[line.index(after: split)...].trimmingCharacters(in: .whitespaces)
            if let quote = value.first, quote == "\"" || quote == "'" {
                value.removeFirst()
                if let end = value.firstIndex(of: quote) { value = String(value[..<end]) }
            } else if let hash = value.range(of: " #") { value = String(value[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces) }
            if !value.isEmpty && !found.contains(value) { found.append(value) }
        }
        return found
    }
    /// `ELEVENLABS_API_KEY`, `ELEVEN_LABS_API_KEY`, `XI_API_KEY` and variants such as `ELEVENLABS_API_KEY_2`.
    public static func isElevenLabsKey(_ name: String) -> Bool {
        let upper = name.uppercased()
        return (upper.contains("ELEVENLABS") || upper.contains("ELEVEN_LABS") || upper.hasPrefix("XI_")) && upper.contains("API_KEY")
    }
}

/// Saves the account list. Each account is decoded on its own, so one that a later version wrote differently is
/// kept as it was rather than wiping the others.
public enum CreditAccountStore {
    public struct Loaded {
        public var accounts: [CreditAccount]
        /// Entries this version couldn't read, written back unchanged.
        public var unreadable: [Data]
    }
    public static func decode(_ data: Data?) -> Loaded {
        guard let data, let items = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return Loaded(accounts: [], unreadable: []) }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        var loaded = Loaded(accounts: [], unreadable: [])
        for item in items {
            guard let raw = try? JSONSerialization.data(withJSONObject: item) else { continue }
            if let account = try? decoder.decode(CreditAccount.self, from: raw) { loaded.accounts.append(account) }
            else { loaded.unreadable.append(raw) }
        }
        return loaded
    }
    public static func encode(_ accounts: [CreditAccount], unreadable: [Data] = []) -> Data? {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var items: [Any] = []
        for account in accounts {
            guard let data = try? encoder.encode(account), let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
            items.append(object)
        }
        items += unreadable.compactMap { try? JSONSerialization.jsonObject(with: $0) }
        return try? JSONSerialization.data(withJSONObject: items, options: [.sortedKeys])
    }
}
