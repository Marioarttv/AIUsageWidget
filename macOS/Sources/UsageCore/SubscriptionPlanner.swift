import Foundation

/// How an account's card and timeline entries are coloured.
public enum PlanStyle: String, Codable {
    case yearly
    /// A free or discounted period, such as a student plan.
    case student
    case monthly
    /// Cancelled: it ends and doesn't renew.
    case ending
    /// Drained, out of use, or its key doesn't work.
    case drained
    case prepaid
    /// A plan with usage limits and no credits.
    case limit
}

/// One dated thing that will happen to an account.
public struct TimelineEvent: Codable, Equatable, Identifiable {
    public enum Kind: String, Codable {
        case refill, planEnds, renewal, charge, creditsExpire, cancelWindowOpens, freePeriodEnds
    }
    public let id: String
    public let accountID: String
    public let account: String
    public let service: CreditService
    public let date: Date
    public let kind: Kind
    public let title: String
    public let style: PlanStyle
    /// Money charged, in `currency`.
    public var charge: Double?
    public var currency: String?
    /// What is lost then if unused, in `unit`.
    public var atRisk: Double?
    public var unit: String?
    /// Comes from a date entered by hand rather than a service's reading, so it stays true when a reading fails.
    public var manual = false
    /// For a day entered by hand (a renewal date): its calendar day, so an alert keeps its id across time zones.
    public var day: String?
}

/// A line on an account's card: "Monthly refill · 10 Jan, 09:00 · back to 100,000", with a countdown to `date`.
public struct AccountFact: Equatable {
    public let label: String
    public let date: Date?
    public let detail: String
}

/// Something the user should act on soon.
public struct NeedsYou: Equatable, Identifiable {
    public enum Reason: String, Codable { case cancelNow, losing, charge, missing, keyFailed, lowBalance }
    public var id: String { accountID + ":" + reason.rawValue }
    public let accountID: String
    public let reason: Reason
    public let text: String
}

/// A total shown in a tile at the top of the view.
public struct CreditTile: Equatable {
    public let title: String
    public let value: String
}

/// Everything the view shows for one account, worked out from its settings and latest reading.
public struct AccountView {
    public let account: CreditAccount
    public let snapshot: CreditSnapshot?
    public var style: PlanStyle
    public var tag = ""
    /// Credits left of a refill plan, or the balance of a prepaid account.
    public var left: Double?
    public var limit: Double?
    public var unit = "credits"
    public var balances: [CreditBalance] = []
    /// The balance was entered by hand on this day.
    public var balanceAsOf: Date?
    public var facts: [AccountFact] = []
    public var notes: [String] = []
    public var events: [TimelineEvent] = []
    /// Later monthly refills of a yearly plan, for the calendar only: they never warn, count or go to the export.
    public var projected: [TimelineEvent] = []
    /// Periods drawn as bands on the calendar: an open-to-cancel free period.
    public var spans: [TimelineSpan] = []
    /// The next time unused credits are lost, and how much.
    public var lossAt: Date?
    public var lossWhy: String?
    public var lossAmount: Double?
    /// The cancel window is open: cancel before this date.
    public var cancelNow: Date?
    public var ended = false
    public var error: String?
    /// What the user still has to enter: "renewal date", "balance", "API key".
    public var missing: [String] = []
    public var lowBalance = false
}

/// Settings for credit notifications.
public struct CreditAlertSettings: Codable, Equatable {
    /// Warn about credits that will be lost only when at least this share of the plan is left.
    public var minimumShare = 0.05
    /// …or, for money balances, at least this much.
    public var minimumMoney = 1.0
    public var lossAlerts = true
    public var chargeAlerts = true
    public var cancelAlerts = true
    public var lowBalanceAlerts = true
    public var refillAlerts = false
    public var digest = false
    public init() {}
}

/// A notification about credits or a subscription. Its `id` is stable, so it is sent once.
public struct CreditAlert: Equatable, Identifiable {
    public let id: String
    public let accountID: String
    public let title: String
    public let body: String
    /// Earlier stages this alert stands for, recorded as sent with it (a first sighting 1 day before doesn't also send
    /// the 7-day and 2-day warnings).
    public var covers: [String] = []
    /// Stops counting as sent once the condition clears, so it can warn again later (a low balance).
    public var condition = false
    /// Forgotten after this, keeping the ledger small.
    public let keepUntil: Date
}

/// Remembers which credit alerts were sent.
public struct CreditAlertLedger: Codable, Equatable {
    private var sent: [String: Date] = [:]
    private var conditions: Set<String> = []
    public init() {}

    /// The alerts not yet sent.
    public func due(_ alerts: [CreditAlert]) -> [CreditAlert] { alerts.filter { sent[$0.id] == nil } }

    public mutating func markSent(_ alerts: [CreditAlert]) {
        for alert in alerts {
            sent[alert.id] = alert.keepUntil
            for id in alert.covers where sent[id] == nil { sent[id] = alert.keepUntil }
            if alert.condition { conditions.insert(alert.id) }
        }
    }
    /// Forgets expired entries, and conditions that no longer hold (`holding`, see `SubscriptionPlanner.holding`),
    /// so they can warn again.
    public mutating func prune(holding: Set<String>, now: Date) {
        for id in conditions where !holding.contains(id) { sent[id] = nil; conditions.remove(id) }
        sent = sent.filter { $0.value > now || conditions.contains($0.key) }
    }
    public func wasSent(_ id: String) -> Bool { sent[id] != nil }
}

/// Builds each account's view, the timeline, the totals and the alerts from settings and readings. Pure: the clock
/// and calendar are passed in.
public struct SubscriptionPlanner {
    public let now: Date
    public let calendar: Calendar
    public init(now: Date, calendar: Calendar = .current) { self.now = now; self.calendar = calendar }

    // MARK: Formatting

    /// A UTC day such as "2030-01-10": alert ids use it, so a timestamp that drifts by seconds, or a time-zone change,
    /// doesn't make a sent alert look new.
    public static func dayKey(_ date: Date) -> String {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let c = utc.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public func count(_ value: Double) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = value < 100 && value.rounded() != value ? 2 : 0
        f.locale = Locale(identifier: "en_US")
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }
    public func money(_ value: Double, _ currency: String = "USD") -> String {
        let code = currency.uppercased()
        let symbol = code == "USD" ? "$" : code == "EUR" ? "€" : code == "GBP" ? "£" : code + " "
        return symbol + String(format: "%.2f", value)
    }
    /// An amount in its unit: "$12.50", "12.50 DIEM", "12,500 credits".
    public func amount(_ value: Double, unit: String) -> String {
        switch unit {
        case "USD": return money(value)
        case "bundled USD": return money(value) + " bundled"
        default: return count(value) + " " + unit
        }
    }
    /// "Thu 10 Jan 2030".
    public func longDay(_ date: Date) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated).year()
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }
    /// "10 Jan", with the year when it isn't this year.
    public func shortDay(_ date: Date) -> String { UsageFormatting.day(date, now: now, calendar: calendar) }

    // MARK: Accounts

    /// `plan` is the effective renewal date: the account's own, or for a linked account the usage card's (entered
    /// by hand or, for ChatGPT, as reported; `planReported` then says the plan may renew or end).
    public func view(_ account: CreditAccount, snapshot: CreditSnapshot?, plan: ManualPlanDate? = nil,
                     planReported: Bool = false, hasKey: Bool = false) -> AccountView {
        let plan = plan ?? account.plan
        var v = AccountView(account: account, snapshot: snapshot, style: .limit)
        if account.service.readsKey && !hasKey { v.missing.append("API key") }
        if account.wantsPlanDate && plan == nil { v.missing.append("renewal date") }
        if let error = snapshot?.error { v.error = error; v.style = .drained }
        switch account.kind {
        case .refillPlan: refillPlan(&v, plan: plan)
        case .prepaid, .limitPlan: balancePlan(&v, plan: plan, reported: planReported)
        }
        if let window = account.cancelWindow {
            let reading = snapshot?.error == nil ? snapshot : nil
            cancelWindow(&v, window, cancelled: reading?.cancelAt, invoiceCents: reading?.invoiceCents,
                         style: account.group == .retired ? .drained : v.style == .drained ? .student : v.style)
        }
        if account.group == .retired { v.style = .drained }
        if account.kind == .prepaid && v.left == nil && v.missing.isEmpty && v.error == nil && !account.service.readsKey {
            v.missing.append("balance")
        }
        if let threshold = account.lowBalance, let money = v.balances.filter(\.isMoney).map(\.amount).nilIfEmpty?.sum,
           money < threshold {
            v.lowBalance = true
        }
        v.events.sort { $0.date < $1.date }
        return v
    }

    /// A plan whose credits refill each period, such as ElevenLabs: the logic of the original accounts page.
    private func refillPlan(_ v: inout AccountView, plan: ManualPlanDate?) {
        let a = v.account
        guard let d = v.snapshot, d.error == nil else {
            v.style = .drained
            if v.snapshot == nil, v.missing.isEmpty { v.error = "Not read yet" }
            return
        }
        let name = a.label
        let unit = d.unit ?? "credits"
        v.unit = unit
        let annual = d.annual
        let ended = d.cancelAt.map { $0 <= now } ?? false
        v.ended = ended
        // A yearly plan refills every month until it ends: a refill that passed since the last reading has happened,
        // so its credits are back to the full plan and the next refill is a month on.
        var refillAt = d.refillAt
        var refilledSinceReading: Date?
        if annual, let reported = d.refillAt, reported <= now, !ended {
            var step = 0
            var next = reported
            while next <= now && step < 13 { step += 1; next = calendar.date(byAdding: .month, value: step, to: reported) ?? .distantFuture }
            refilledSinceReading = calendar.date(byAdding: .month, value: step - 1, to: reported)
            refillAt = next > now ? next : nil
        }
        let left = refilledSinceReading != nil ? (d.limit ?? 0) : (d.left ?? 0)
        v.left = left; v.limit = d.limit
        if d.cancelAt != nil && !annual { v.style = .ending }
        else if annual { v.style = .yearly }
        else if d.discounted { v.style = .student }
        else { v.style = .monthly }
        let style = a.group == .retired ? PlanStyle.drained : v.style
        let refillsBeforeEnd = refillAt.map { refill in d.cancelAt.map { refill < $0.addingTimeInterval(-60) } ?? true } ?? false
        v.tag = [d.tier, annual ? "yearly" : "monthly", d.discounted && !annual ? "free / discounted" : nil,
                 d.cancelAt.map { _ in ended ? "ended" : annual ? "renewal off" : "cancelled" },
                 d.status.flatMap { $0 == "active" ? nil : $0 }].compactMap { $0 }.joined(separator: " · ")
        let limitText = count(d.limit ?? 0)

        if refillsBeforeEnd, let refill = refillAt {
            v.facts.append(AccountFact(label: "Monthly refill", date: refill, detail: "back to \(limitText)"))
            v.events.append(event(a, .refill, refill, "\(name) refills to \(limitText)"
                                  + (annual ? "" : d.discounted ? " · still free" : ""), style,
                                  atRisk: left, unit: unit))
            v.lossAt = refill; v.lossWhy = "refills"
            // The refills after the next one, up to the plan's end or yearly renewal (a year at most).
            if annual {
                let end = (d.cancelAt ?? d.invoiceAt ?? calendar.date(byAdding: .year, value: 1, to: refill) ?? refill).addingTimeInterval(-60)
                for step in 1...12 {
                    guard let later = calendar.date(byAdding: .month, value: step, to: refill), later < end else { break }
                    v.projected.append(event(a, .refill, later, "\(name) refills to \(limitText) · monthly refill of the yearly plan",
                                             style, unit: unit))
                }
            }
        }
        if let refilled = refilledSinceReading {
            v.notes.append("Refilled on \(shortDay(refilled)) since the last reading, so the full \(limitText) is assumed until it's read again.")
        }
        if let cancel = d.cancelAt {
            if annual {
                v.facts.append(AccountFact(label: "Plan ends", date: cancel, detail: "renewal is off"))
                v.events.append(event(a, .planEnds, cancel, "\(name) yearly plan ends · renewal is off", style, atRisk: left, unit: unit))
                v.notes.append("Renewal is off, so it won't charge again and ends on \(longDay(cancel)). Turn renewal back on to keep it.")
            } else {
                v.facts.append(AccountFact(label: ended ? "Ended" : "Ends", date: cancel, detail: "no renewal"))
                v.events.append(event(a, .planEnds, cancel, "\(name) ends · cancelled, \(count(left)) \(unit) \(ended ? "lost" : "left")",
                                      style, atRisk: left, unit: unit))
                if !ended && a.group == .active {
                    v.notes.append("Whatever is left on \(shortDay(cancel)) is lost, so this one pays first.")
                }
            }
            if v.lossAt.map({ cancel < $0 }) ?? true { v.lossAt = cancel; v.lossWhy = "ends" }
        } else if let invoice = d.invoiceAt {
            let cents = d.invoiceCents ?? 0
            let charge = money(Double(cents) / 100, d.currency ?? "USD")
            if annual {
                v.facts.append(AccountFact(label: "Yearly renewal", date: invoice, detail: charge))
                var e = event(a, .renewal, invoice, "\(name) renews for another year · \(charge)", style)
                e.charge = Double(cents) / 100; e.currency = d.currency ?? "USD"
                v.events.append(e)
                v.notes.append("Auto-renews on \(longDay(invoice)) for \(charge) unless you cancel before then.")
            } else {
                v.facts.append(AccountFact(label: "Next charge", date: invoice, detail: charge + (d.discounted ? " (discount)" : "")))
                if cents > 0 {
                    var e = event(a, .charge, invoice, "\(name) charges \(charge)", style)
                    e.charge = Double(cents) / 100; e.currency = d.currency ?? "USD"
                    v.events.append(e)
                }
            }
        }
        if let change = d.pendingChange { v.facts.append(AccountFact(label: "Pending change", date: nil, detail: change)) }
        if let used = d.voiceSlotsUsed, let limit = d.voiceSlotLimit {
            v.facts.append(AccountFact(label: "Voice slots", date: nil, detail: "\(used) of \(limit) used"))
        }
        if a.group == .retired && d.cancelAt == nil && refillsBeforeEnd, let refill = refillAt {
            v.notes.append("Not in the payer order, but not cancelled either: it refills to \(limitText) on \(shortDay(refill)).")
        }
        if let notes = a.notes, !notes.isEmpty { v.notes.append(notes) }
        // A plan date entered by hand for a refill plan, when the service doesn't report one.
        if d.cancelAt == nil && d.invoiceAt == nil, let plan { planDate(&v, plan, reported: false, style: style) }
    }

    private func cancelWindow(_ v: inout AccountView, _ w: CancelWindow, cancelled: Date?, invoiceCents: Int?, style: PlanStyle) {
        let a = v.account
        if let cancelled {
            v.notes.append("Cancelled. It stays free until it ends on \(longDay(cancelled)).")
            return
        }
        let inWindow = now >= w.opens && now < w.freeUntil
        v.facts.append(AccountFact(label: "Cancel window", date: now < w.opens ? w.opens : w.freeUntil,
                                   detail: "\(shortDay(w.opens)) until before \(longDay(w.freeUntil))"))
        v.facts.append(AccountFact(label: "If not cancelled", date: nil, detail: "\(w.costAfter) from \(longDay(w.freeUntil))"))
        var opens = event(a, .cancelWindowOpens, w.opens, "\(a.label): last free month starts · cancel it from now on", style)
        var ends = event(a, .freePeriodEnds, w.freeUntil, "\(a.label) free period ends · \(w.costAfter) from here unless cancelled",
                         .ending)
        opens.manual = true; ends.manual = true
        v.events += [opens, ends]
        v.spans.append(TimelineSpan(id: "\(a.id):cancel-window", accountID: a.id, account: a.label, kind: .cancelWindow,
                                    start: w.opens, end: w.freeUntil, title: "\(a.label): cancel window"))
        if inWindow { v.cancelNow = w.freeUntil }
        if inWindow {
            v.notes.append("Cancel now. The last free month has started. Cancelling keeps it free until \(longDay(w.freeUntil)) "
                           + "and stops the \(w.costAfter) charge.")
        } else if now < w.opens {
            v.notes.append("Don't cancel yet. Cancel once the last free month starts on \(longDay(w.opens)), and before "
                           + "\(longDay(w.freeUntil)), so it never charges.")
        } else {
            v.notes.append("The free period is over and no cancellation is set: it now costs \(w.costAfter).")
        }
        if let cents = invoiceCents, cents > 0 { v.notes.append("The next invoice is \(money(Double(cents) / 100)), not $0.") }
    }

    /// Plans with usage limits and prepaid balances.
    private func balancePlan(_ v: inout AccountView, plan: ManualPlanDate?, reported: Bool) {
        let a = v.account
        v.style = a.kind == .prepaid ? .prepaid : .limit
        var balances = v.snapshot?.error == nil ? (v.snapshot?.balances ?? []) : []
        if balances.isEmpty, let manual = a.manualBalance {
            let unit = a.balanceUnit ?? (a.kind == .prepaid ? "USD" : "credits")
            balances = [CreditBalance(unit: unit, amount: manual, isMoney: unit == "USD")]
            v.balanceAsOf = a.balanceAsOf
        }
        v.balances = balances
        if a.kind == .prepaid { v.unit = a.currency }
        if let first = balances.first {
            let money = balances.filter(\.isMoney)
            v.left = money.isEmpty ? first.amount : money.map(\.amount).reduce(0, +)
            v.unit = money.isEmpty ? first.unit : "USD"
        }
        if let t = v.snapshot?.tier { v.tag = t }
        if let plan { planDate(&v, plan, reported: reported, style: v.style) }
        if let expires = a.balanceExpires {
            let left = v.left
            v.facts.append(AccountFact(label: expires <= now ? "Expired" : "Balance expires", date: expires,
                                       detail: left.map { "\(amount($0, unit: v.unit)) left" } ?? "balance unknown"))
            v.events.append(event(a, .creditsExpire, expires, "\(a.label): " + (left.map { amount($0, unit: v.unit) } ?? "credits")
                                  + " expire", .ending, atRisk: left, unit: v.unit))
            if expires > now, let left, left > 0, v.lossAt.map({ expires < $0 }) ?? true {
                v.lossAt = expires; v.lossWhy = "expire"; v.lossAmount = left
            }
        }
        // Prepaid top-ups: oldest-first use means what remains is the newest money, so a top-up expiring loses only
        // what the balance holds beyond the top-ups that expire later.
        let balance = v.balances.filter(\.isMoney).map(\.amount).nilIfEmpty?.sum
        for topUp in a.topUps.sorted(by: { $0.expires < $1.expires }) {
            // An expired top-up is gone: only those still valid share the balance.
            let later = a.topUps.filter { $0.expires > topUp.expires && $0.expires > now }.map(\.amount).reduce(0, +)
            let atRisk = topUp.expires <= now ? 0 : balance.map { min(topUp.amount, max(0, $0 - later)) } ?? topUp.amount
            let what = "\(money(topUp.amount, a.currency)) top-up of \(shortDay(topUp.purchased))"
            v.facts.append(AccountFact(label: topUp.expires <= now ? "Top-up expired" : "Top-up expires", date: topUp.expires,
                                       detail: what + (topUp.expires <= now ? "" : atRisk > 0 ? " · \(balance == nil ? "up to " : "")\(money(atRisk, a.currency)) unused" : " · used up")))
            guard atRisk > 0 else { continue }
            v.events.append(event(a, .creditsExpire, topUp.expires, "\(a.label): \(what) expires · "
                                  + "\(balance == nil ? "up to " : "")\(money(atRisk, a.currency)) unused", .ending,
                                  atRisk: atRisk, unit: "USD", key: topUp.id))
            if topUp.expires > now, v.lossAt.map({ topUp.expires < $0 }) ?? true {
                v.lossAt = topUp.expires; v.lossWhy = "expires"; v.lossAmount = atRisk
            }
        }
        if let frozen = v.snapshot?.frozen, frozen > 0 {
            v.facts.append(AccountFact(label: "Held", date: nil, detail: money(frozen) + " reserved for running requests"))
        }
        if let bonus = v.snapshot?.bonus {
            v.facts.append(AccountFact(label: "Bonus", date: nil, detail: money(bonus) + " promotional, may expire sooner"))
        }
        if let diem = v.balances.first(where: { $0.unit == "DIEM" }), diem.amount > 0, let reset = v.snapshot?.epochResetsAt {
            v.facts.append(AccountFact(label: "DIEM resets", date: reset, detail: "unused DIEM doesn't roll over"))
        }
        if a.service == .venice, v.balances.contains(where: { $0.unit == "bundled USD" && $0.amount > 0 }) {
            v.notes.append("Bundled credits come with the plan each month; Venice doesn't document whether unused ones carry over.")
        }
        if a.service == .atlasCloud && !a.topUps.isEmpty {
            v.notes.append("Purchased credit expires 365 days after purchase. Assumes the oldest credit is used first.")
        }
        if let notes = a.notes, !notes.isEmpty { v.notes.append(notes) }
    }

    private func planDate(_ v: inout AccountView, _ plan: ManualPlanDate, reported: Bool, style: PlanStyle) {
        let a = v.account
        let price = a.price.map { money($0, a.currency) }
        // A date reported by ChatGPT is when the paid period ends; it isn't rolled forward like one entered by hand.
        if reported {
            if plan.date <= now {
                v.facts.append(AccountFact(label: "Paid until", date: plan.date, detail: "no renewal recorded yet"))
            } else {
                v.facts.append(AccountFact(label: "Renews or ends", date: plan.date, detail: price ?? "as ChatGPT reports"))
                var e = event(a, .renewal, plan.date, "\(a.label) renews or ends" + (price.map { " · \($0)" } ?? ""), style)
                e.charge = a.price; e.currency = a.currency; e.manual = true
                v.events.append(e)
            }
            return
        }
        let next = plan.upcoming(now: now, calendar: calendar)
        switch plan.cycle {
        case .ends:
            let ended = next < calendar.startOfDay(for: now)
            v.ended = v.ended || ended
            v.facts.append(AccountFact(label: ended ? "Ended" : "Plan ends", date: next, detail: "no renewal"))
            var e = event(a, .planEnds, next, "\(a.label) ends · no renewal", .ending, atRisk: v.left, unit: v.unit)
            e.manual = true; e.day = localDay(next)
            v.events.append(e)
            if !ended, v.style != .prepaid { v.style = .ending }
        case .monthly, .yearly:
            v.facts.append(AccountFact(label: plan.cycle == .yearly ? "Yearly renewal" : "Renews", date: next,
                                       detail: price ?? plan.cycle.rawValue))
            var e = event(a, .renewal, next, "\(a.label) renews" + (price.map { " · \($0)" } ?? ""), style)
            e.charge = a.price; e.currency = a.currency
            e.manual = true; e.day = localDay(next)
            v.events.append(e)
        }
    }

    private func localDay(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private func event(_ a: CreditAccount, _ kind: TimelineEvent.Kind, _ date: Date, _ title: String, _ style: PlanStyle,
                       atRisk: Double? = nil, unit: String? = nil, key: String? = nil) -> TimelineEvent {
        TimelineEvent(id: "\(a.id):\(kind.rawValue):\(key ?? String(Int(date.timeIntervalSince1970)))", accountID: a.id,
                      account: a.label, service: a.service, date: date, kind: kind, title: title, style: style,
                      charge: nil, currency: nil, atRisk: atRisk, unit: unit)
    }

    // MARK: Whole view

    /// Events from two days ago on, soonest first.
    public func timeline(_ views: [AccountView]) -> [TimelineEvent] {
        views.flatMap(\.events).filter { $0.date > now.addingTimeInterval(-2 * 86400) }.sorted { $0.date < $1.date }
    }

    /// The timeline, each yearly plan's later monthly refills, and what already happened (`past`, from `EventHistory`),
    /// for the Coming Up calendar.
    public func calendarEvents(_ views: [AccountView], past: [TimelineEvent] = []) -> [TimelineEvent] {
        let current = timeline(views) + views.flatMap(\.projected).filter { $0.date > now }
        let shown = Set(current.map(\.id))
        return (current + past.filter { !shown.contains($0.id) && $0.date <= now }).sorted { $0.date < $1.date }
    }

    /// Every band for the calendar.
    public func spans(_ views: [AccountView]) -> [TimelineSpan] { views.flatMap(\.spans).sorted { $0.start < $1.start } }

    /// Totals: refill-plan credits usable now, the next two "spend by" dates, the next refills, and prepaid money.
    public func tiles(_ views: [AccountView]) -> [CreditTile] {
        var tiles: [CreditTile] = []
        let active = views.filter { $0.account.group == .active && $0.error == nil && !$0.ended }
        let refill = active.filter { $0.account.kind == .refillPlan && $0.snapshot != nil }
        if !refill.isEmpty {
            let services = Set(refill.map(\.account.service))
            let prefix = services.count == 1 ? refill[0].account.service.title + " " : ""
            tiles.append(CreditTile(title: prefix + "credits usable now", value: count(refill.compactMap(\.left).reduce(0, +))))
            let losses = refill.filter { ($0.left ?? 0) > 0 && ($0.lossAt.map { $0 > now } ?? false) }
                .sorted { $0.lossAt! < $1.lossAt! }.prefix(2)
            for v in losses {
                let short = v.account.label.components(separatedBy: " (").first ?? v.account.label
                tiles.append(CreditTile(title: "Spend by \(shortDay(v.lossAt!)) (\(short) \(v.lossWhy ?? ""))", value: count(v.left ?? 0)))
            }
            let refills = refill.reduce(0.0) { sum, v in
                guard let d = v.snapshot, let r = d.refillAt else { return sum }
                return sum + ((d.cancelAt.map { r < $0.addingTimeInterval(-60) } ?? true) ? (d.limit ?? 0) : 0)
            }
            tiles.append(CreditTile(title: "Next refills, all in use", value: count(refills)))
        }
        let money = active.filter { $0.account.kind == .prepaid }.flatMap(\.balances).filter(\.isMoney).map(\.amount)
        if !money.isEmpty { tiles.append(CreditTile(title: "Prepaid balance", value: self.money(money.reduce(0, +)))) }
        return tiles
    }

    /// A day entered by hand lasts until its end: a renewal "today" hasn't passed at 9:00.
    private func end(of e: TimelineEvent) -> Date {
        e.day == nil ? e.date : calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: e.date)) ?? e.date
    }

    /// Every upcoming loss: the refill or plan end, and each day credits or top-ups expire (amounts on one day added up),
    /// so a small expiring top-up never hides a larger one after it.
    func losses(_ v: AccountView) -> [(Date, Double?, String?)] {
        var result: [(Date, Double?, String?)] = []
        if let loss = v.lossAt, loss > now, v.lossWhy == "refills" || v.lossWhy == "ends" { result.append((loss, v.lossAmount ?? v.left, v.lossWhy)) }
        let expiring = Dictionary(grouping: v.events.filter { $0.kind == .creditsExpire && $0.date > now && ($0.atRisk ?? 0) > 0 }) {
            Self.dayKey($0.date)
        }
        for (_, group) in expiring.sorted(by: { $0.key < $1.key }) {
            let total = group.compactMap(\.atRisk).reduce(0, +)
            result.append((group.map(\.date).min()!, min(total, v.left ?? total), "expire"))
        }
        return result.sorted { $0.0 < $1.0 }
    }

    /// Whether an amount about to be lost is worth a warning.
    private func meaningful(_ v: AccountView, _ amount: Double?, settings: CreditAlertSettings) -> Bool {
        guard let amount, amount > 0 else { return false }
        if let limit = v.limit, limit > 0 { return amount >= limit * settings.minimumShare }
        if v.unit == "USD" { return amount >= settings.minimumMoney }
        return amount >= 1
    }

    /// What needs the user: an open cancel window, credits lost within 2 days, a charge within 3 days, a missing date,
    /// balance or key, a failing key, or a low balance. Retired accounts never ask.
    public func needsYou(_ views: [AccountView], settings: CreditAlertSettings = CreditAlertSettings()) -> [NeedsYou] {
        var items: [NeedsYou] = []
        for v in views where v.account.group != .retired {
            let a = v.account
            if let until = v.cancelNow {
                items.append(NeedsYou(accountID: a.id, reason: .cancelNow, text: "Cancel \(a.label) before \(longDay(until)) "
                                      + "(free period ends; \(a.cancelWindow?.costAfter ?? "charges") after)"))
            }
            if let (loss, lost, why) = losses(v).first(where: { $0.0.timeIntervalSince(now) <= 2 * 86400 && meaningful(v, $0.1, settings: settings) }) {
                items.append(NeedsYou(accountID: a.id, reason: .losing, text: "\(amount(lost!, unit: v.unit)) on \(a.label) "
                                      + "\(why == "refills" ? "are lost at the refill" : "will be lost") \(relative(loss))"))
            }
            if let charge = v.events.first(where: { ($0.kind == .renewal || $0.kind == .charge) && ($0.charge ?? 0) > 0
                && end(of: $0) > now && $0.date.timeIntervalSince(now) <= 3 * 86400 }) {
                items.append(NeedsYou(accountID: a.id, reason: .charge,
                                      text: "\(a.label) charges \(money(charge.charge!, charge.currency ?? "USD")) \(relative(charge.date))"))
            }
            if let error = v.error, error != "Not read yet" {
                items.append(NeedsYou(accountID: a.id, reason: .keyFailed, text: "\(a.label): \(error)"))
            }
            if v.lowBalance, let left = v.left {
                items.append(NeedsYou(accountID: a.id, reason: .lowBalance, text: "\(a.label) is down to \(amount(left, unit: v.unit))"))
            }
            if !v.missing.isEmpty {
                items.append(NeedsYou(accountID: a.id, reason: .missing,
                                      text: "\(a.label): add the " + v.missing.joined(separator: " and ")))
            }
        }
        return items
    }

    /// "in 3 days", "in 5 h", "tomorrow at 09:00" kept simple: days and hours.
    public func relative(_ date: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds <= 0 { return "now" }
        let hours = Int(seconds / 3600)
        if hours < 1 { return "in \(max(1, Int(seconds / 60))) min" }
        if hours < 48 { return "in \(hours) h" }
        return "in \(hours / 24) days"
    }

    /// The notifications that apply now. Each has a stable id; the ledger sends it once.
    public func alerts(_ views: [AccountView], settings: CreditAlertSettings) -> [CreditAlert] {
        var alerts: [CreditAlert] = []
        let day: TimeInterval = 86400
        for v in views where v.account.group != .retired {
            let a = v.account
            let readable = v.error == nil
            // Amounts need a recent successful reading, or a balance entered by hand; dates entered by hand always count.
            let fresh = v.snapshot.map { now.timeIntervalSince($0.updatedAt) < 6 * 3600 }
                ?? (!a.service.readsKey && (a.manualBalance != nil || !a.topUps.isEmpty || a.balanceExpires != nil))
            // Credits that will be lost: at 7, 2 and 1 days before, only the tightest stage reached.
            if settings.lossAlerts, readable, fresh {
              for (loss, lost, lossWhy) in losses(v) {
                let stages = [7, 2, 1].filter { loss.timeIntervalSince(now) <= Double($0) * day }
                if let stage = stages.last, meaningful(v, lost, settings: settings) {
                    let base = "\(a.id):loss:\(Self.dayKey(loss)):"
                    let why = lossWhy == "refills" ? "is reset at the refill" : lossWhy == "ends" ? "is lost when the plan ends"
                        : "expires"
                    alerts.append(CreditAlert(id: base + "\(stage)d", accountID: a.id,
                                              title: "\(a.label): use \(amount(lost!, unit: v.unit)) \(relative(loss))",
                                              body: "What's left \(why) on \(longDay(loss)).",
                                              covers: stages.dropLast().map { base + "\($0)d" }, keepUntil: loss.addingTimeInterval(2 * day)))
                }
              }
            }
            for e in v.events where end(of: e) > now {
                let until = e.date.timeIntervalSince(now)
                switch e.kind {
                case .renewal, .charge:
                    // A charge read from a service needs a recent reading; one entered by hand always counts.
                    guard settings.chargeAlerts, e.manual || (readable && fresh), let charge = e.charge, charge > 0,
                          until <= 3 * day else { continue }
                    alerts.append(CreditAlert(id: "\(a.id):charge:\(e.day ?? Self.dayKey(e.date))", accountID: a.id,
                                              title: "\(a.label) charges \(money(charge, e.currency ?? "USD")) \(relative(e.date))",
                                              body: "\(e.title), on \(longDay(e.date)). Cancel before then if you don't want it.",
                                              keepUntil: e.date.addingTimeInterval(2 * day)))
                case .freePeriodEnds:
                    guard settings.cancelAlerts, until <= 3 * day, let w = a.cancelWindow else { continue }
                    alerts.append(CreditAlert(id: "\(a.id):free-ends:\(Self.dayKey(e.date))", accountID: a.id,
                                              title: "Last chance: cancel \(a.label)",
                                              body: "The free period ends \(relative(e.date)) (\(longDay(e.date))). Then it costs \(w.costAfter).",
                                              keepUntil: e.date.addingTimeInterval(2 * day)))
                default: continue
                }
            }
            if settings.cancelAlerts, let until = v.cancelNow, let w = a.cancelWindow {
                alerts.append(CreditAlert(id: "\(a.id):cancel-open:\(Self.dayKey(w.opens))", accountID: a.id,
                                          title: "You can cancel \(a.label) now",
                                          body: "The last free month has started. Cancel before \(longDay(until)) to keep it free; "
                                              + "otherwise it costs \(w.costAfter).",
                                          keepUntil: until.addingTimeInterval(2 * day)))
            }
            if settings.lowBalanceAlerts, readable, fresh, v.lowBalance, let left = v.left, let threshold = a.lowBalance {
                alerts.append(CreditAlert(id: "\(a.id):low", accountID: a.id, title: "\(a.label) balance is low",
                                          body: "\(amount(left, unit: v.unit)) left, below your \(money(threshold, a.currency)) warning.",
                                          condition: true, keepUntil: now.addingTimeInterval(60 * day)))
            }
        }
        return alerts
    }

    /// Low-balance warnings that stay sent: the balance is still below 110% of the threshold, or unknown. Only a
    /// recovery above that lets the warning fire again after the next drain.
    public func holding(_ views: [AccountView]) -> Set<String> {
        Set(views.compactMap { v in
            guard let threshold = v.account.lowBalance else { return nil }
            let money = v.balances.filter(\.isMoney).map(\.amount)
            if v.error != nil || money.isEmpty { return "\(v.account.id):low" }
            return money.reduce(0, +) < threshold * 1.1 ? "\(v.account.id):low" : nil
        })
    }

    /// A refill that happened since the last reading: the old refill date has passed and a later one is reported.
    public func refilled(_ account: CreditAccount, old: CreditSnapshot?, new: CreditSnapshot) -> CreditAlert? {
        guard let before = old?.refillAt, let after = new.refillAt, before <= now, after.timeIntervalSince(before) > 86400,
              account.group != .retired else { return nil }
        return CreditAlert(id: "\(account.id):refilled:\(Self.dayKey(before))", accountID: account.id,
                           title: "\(account.label) refilled", body: "Back to \(count(new.left ?? new.limit ?? 0)) \(new.unit ?? "credits").",
                           keepUntil: now.addingTimeInterval(7 * 86400))
    }

    /// One morning summary per day, from 8:00, when something is coming up within a week or needs the user.
    public func digest(_ views: [AccountView], settings: CreditAlertSettings) -> CreditAlert? {
        guard settings.digest, calendar.component(.hour, from: now) >= 8 else { return nil }
        let soon = timeline(views).filter { $0.date > now && $0.date.timeIntervalSince(now) <= 7 * 86400 }.prefix(3)
        let needs = needsYou(views, settings: settings)
        guard !soon.isEmpty || !needs.isEmpty else { return nil }
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        let lines = needs.prefix(2).map(\.text) + soon.map { "\(shortDay($0.date)): \($0.title)" }
        return CreditAlert(id: "digest:\(c.year!)-\(c.month!)-\(c.day!)", accountID: "digest",
                           title: needs.isEmpty ? "Subscriptions this week" : "Subscriptions: \(needs.count) need you",
                           body: lines.joined(separator: "\n"), keepUntil: now.addingTimeInterval(2 * 86400))
    }
}

private extension Array where Element == Double {
    var nilIfEmpty: [Double]? { isEmpty ? nil : self }
    var sum: Double { reduce(0, +) }
}
