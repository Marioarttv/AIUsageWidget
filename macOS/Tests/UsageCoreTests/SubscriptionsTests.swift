import XCTest
@testable import UsageCore

/// Made-up responses shaped like the services' real ones.
enum CreditFixtures {
    static func elevenLabs(used: Int = 30_000, limit: Int = 120_000, reset: Int, billing: String = "monthly_period",
                           cancelAt: Int? = nil, invoiceAt: Int? = nil, cents: Int = 0, discounted: Bool = false) -> Data {
        let pending = cancelAt.map { #"{"kind":"cancellation","timestamp_seconds":\#($0)}"# } ?? "null"
        let discounts = discounted ? #"[{"discount_percent_off":null,"discount_amount_off":2200.0}]"# : "[]"
        let invoice = invoiceAt.map {
            #"{"amount_due_cents":\#(cents),"subtotal_cents":2200,"discounts":\#(discounts),"next_payment_attempt_unix":\#($0)}"#
        } ?? "null"
        return Data(#"""
        {"tier":"creator","character_count":\#(used),"character_limit":\#(limit),"next_character_count_reset_unix":\#(reset),
         "voice_slots_used":3,"voice_limit":30,"currency":"usd","status":"active","billing_period":"\#(billing)",
         "character_refresh_period":"monthly_period","next_invoice":\#(invoice),"pending_change":\#(pending)}
        """#.utf8)
    }
    static let elevenLabsUser = Data(#"{"user_id":"user-123","workspace_id":"w","subscription":{},"is_new_user":false}"#.utf8)
    static let venice = Data(#"""
    {"data":{"accessPermitted":true,"apiTier":{"id":"paid","isCharged":true},
     "balances":{"USD":0.5,"DIEM":0,"BUNDLED_CREDITS":42.25},"keyExpiration":null,
     "nextEpochBegins":"2030-01-11T00:00:00.000Z","rateLimits":[]}}
    """#.utf8)
    static let atlas = Data(#"""
    {"object":"balance","scope":"account","account":{"id":"acc_1","name":"Example","type":"team"},
     "available":{"value":"125.500000","currency":"usd"},"cash":{"value":"120.500000","currency":"usd"},
     "bonus":{"value":"5.000000","currency":"usd"},"subscription_bonus":{"value":"0.000000","currency":"usd"},
     "frozen":{"value":"1.250000","currency":"usd"},"credit_grant":{"status":"active"},"request_id":"req_1"}
    """#.utf8)
    static func codex(balance: String) -> Data {
        Data(#"""
        {"rateLimits":{"limitId":"codex","primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":1894000000},
         "credits":{"hasCredits":true,"unlimited":false,"balance":\#(balance)},"planType":"plus"}}
        """#.utf8)
    }
}

final class SubscriptionsTests: XCTestCase {
    /// Thursday 10 Jan 2030, 12:00 UTC.
    let now = Date(timeIntervalSince1970: 1_894_276_800)
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    var planner: SubscriptionPlanner { SubscriptionPlanner(now: now, calendar: utc) }
    func at(days: Double) -> Date { now.addingTimeInterval(days * 86400) }
    func unix(days: Double) -> Int { Int(at(days: days).timeIntervalSince1970) }
    func eleven(_ label: String = "Account", group: AccountGroup = .active) -> CreditAccount {
        var a = CreditAccount(id: label.lowercased(), service: .elevenLabs, label: label); a.group = group; return a
    }
    func snapshot(_ data: Data, at date: Date? = nil) throws -> CreditSnapshot {
        try CreditParser.elevenLabs(subscription: data, user: CreditFixtures.elevenLabsUser, now: date ?? now)
    }

    // MARK: Parsing

    func testParsesElevenLabsSubscription() throws {
        let s = try snapshot(CreditFixtures.elevenLabs(reset: unix(days: 5), billing: "annual_period", cancelAt: unix(days: 200),
                                                      invoiceAt: unix(days: 200), cents: 0, discounted: true))
        XCTAssertEqual(s.limit, 120_000); XCTAssertEqual(s.used, 30_000); XCTAssertEqual(s.left, 90_000)
        XCTAssertTrue(s.annual); XCTAssertTrue(s.discounted)
        XCTAssertEqual(s.refillAt, at(days: 5)); XCTAssertEqual(s.cancelAt, at(days: 200))
        XCTAssertEqual(s.invoiceCents, 0); XCTAssertEqual(s.voiceSlotsUsed, 3); XCTAssertEqual(s.voiceSlotLimit, 30)
        XCTAssertEqual(s.identity, CreditParser.identity("user-123"))
        XCTAssertNotEqual(s.identity, "user-123", "only a hash of the account ID is kept")
        XCTAssertThrowsError(try CreditParser.elevenLabs(subscription: Data("{}".utf8), now: now))
    }
    func testParsesVeniceAtlasAndCodexCredits() throws {
        let v = try CreditParser.venice(CreditFixtures.venice, now: now)
        XCTAssertEqual(v.balances.map(\.unit), ["USD", "bundled USD", "DIEM"])
        XCTAssertEqual(v.money ?? 0, 42.75, accuracy: 0.001)
        XCTAssertEqual(v.tier, "paid")
        XCTAssertEqual(v.epochResetsAt, Date(timeIntervalSince1970: 1_894_320_000))
        let a = try CreditParser.atlasCloud(CreditFixtures.atlas, now: now)
        XCTAssertEqual(a.money ?? 0, 125.5, accuracy: 0.001)
        XCTAssertEqual(a.frozen ?? 0, 1.25, accuracy: 0.001); XCTAssertEqual(a.bonus ?? 0, 5, accuracy: 0.001)
        XCTAssertThrowsError(try CreditParser.atlasCloud(Data(#"{"error":{"type":"auth"}}"#.utf8), now: now))
        // Codex reports the balance as a string; a number works too.
        XCTAssertEqual(try UsageParser.codex(CreditFixtures.codex(balance: #""1234.5000""#), now: now).credits?.balance, 1234.5)
        XCTAssertEqual(CreditParser.codexCredits(CreditFixtures.codex(balance: "77"))?.balance, 77)
        XCTAssertNil(try UsageParser.claude(Data(#"{"five_hour":{"utilization":10}}"#.utf8), now: now).credits)
    }

    // MARK: ElevenLabs rules

    func testStudentPlanCancelWindow() throws {
        var a = eleven("Student")
        a.cancelWindow = CancelWindow(opens: at(days: 7), freeUntil: at(days: 38), costAfter: "$22 / month")
        let data = CreditFixtures.elevenLabs(reset: unix(days: 7), invoiceAt: unix(days: 7), cents: 0, discounted: true)
        let before = planner.view(a, snapshot: try snapshot(data))
        XCTAssertEqual(before.style, .student)
        XCTAssertNil(before.cancelNow)
        XCTAssertTrue(before.notes.contains { $0.hasPrefix("Don't cancel yet") })
        XCTAssertEqual(Set(before.events.map(\.kind)), [.refill, .cancelWindowOpens, .freePeriodEnds])
        XCTAssertFalse(before.events.contains { $0.kind == .charge }, "a $0 invoice is no charge")
        // From the moment the window opens until one second before the free period ends.
        for date in [at(days: 7), at(days: 38).addingTimeInterval(-1)] {
            let v = SubscriptionPlanner(now: date, calendar: utc).view(a, snapshot: try snapshot(data, at: date))
            XCTAssertEqual(v.cancelNow, at(days: 38)); XCTAssertTrue(v.notes.contains { $0.hasPrefix("Cancel now") })
        }
        let after = SubscriptionPlanner(now: at(days: 38), calendar: utc).view(a, snapshot: try snapshot(data, at: at(days: 38)))
        XCTAssertNil(after.cancelNow)
        XCTAssertTrue(after.notes.contains { $0.hasPrefix("The free period is over") })
        // Once cancelled, it simply ends.
        let cancelled = planner.view(a, snapshot: try snapshot(CreditFixtures.elevenLabs(reset: unix(days: 7), cancelAt: unix(days: 38),
                                                                                        discounted: true)))
        XCTAssertEqual(cancelled.style, .ending)
        XCTAssertNil(cancelled.cancelNow)
        XCTAssertTrue(cancelled.notes.contains { $0.hasPrefix("Cancelled. It stays free") })
        XCTAssertFalse(cancelled.events.contains { $0.kind == .cancelWindowOpens })
    }
    func testRefillCountsOnlyWhenMoreThanAMinuteBeforeTheEnd() throws {
        let cancel = unix(days: 10)
        let tight = planner.view(eleven(), snapshot: try snapshot(CreditFixtures.elevenLabs(reset: cancel - 59, cancelAt: cancel)))
        XCTAssertFalse(tight.events.contains { $0.kind == .refill })
        XCTAssertEqual(tight.lossWhy, "ends"); XCTAssertEqual(tight.lossAt, at(days: 10))
        let early = planner.view(eleven(), snapshot: try snapshot(CreditFixtures.elevenLabs(reset: cancel - 61, cancelAt: cancel)))
        XCTAssertTrue(early.events.contains { $0.kind == .refill })
        XCTAssertEqual(early.lossWhy, "refills", "the refill comes first, so that's when unused credits go")
        let none = planner.view(eleven(), snapshot: try snapshot(CreditFixtures.elevenLabs(reset: cancel + 3600, cancelAt: cancel)))
        XCTAssertFalse(none.events.contains { $0.kind == .refill })
        XCTAssertTrue(none.notes.contains { $0.contains("is lost, so this one pays first") })
    }
    func testAnnualPlanRenewsAtTheInvoiceAndLosesAtTheMonthlyRefill() throws {
        let renewing = planner.view(eleven(), snapshot: try snapshot(CreditFixtures.elevenLabs(
            reset: unix(days: 20), billing: "annual_period", invoiceAt: unix(days: 300), cents: 24_000)))
        XCTAssertEqual(renewing.style, .yearly)
        let renewal = try XCTUnwrap(renewing.events.first { $0.kind == .renewal })
        XCTAssertEqual(renewal.date, at(days: 300)); XCTAssertEqual(renewal.charge, 240.00)
        XCTAssertEqual(renewing.lossAt, at(days: 20)); XCTAssertEqual(renewing.lossWhy, "refills")
        XCTAssertTrue(renewing.notes.contains { $0.contains("for $240.00 unless you cancel") })
        let off = planner.view(eleven(), snapshot: try snapshot(CreditFixtures.elevenLabs(
            reset: unix(days: 20), billing: "annual_period", cancelAt: unix(days: 300), invoiceAt: unix(days: 300))))
        XCTAssertEqual(off.style, .yearly)
        XCTAssertTrue(off.tag.contains("renewal off"))
        XCTAssertTrue(off.events.contains { $0.kind == .planEnds && $0.date == self.at(days: 300) })
        XCTAssertFalse(off.events.contains { $0.kind == .renewal })
    }
    func testYearlyPlanShowsEveryMonthlyRefillOnTheCalendarOnly() throws {
        let refill = at(days: 20)
        let renewing = planner.view(eleven(), snapshot: try snapshot(CreditFixtures.elevenLabs(
            reset: unix(days: 20), billing: "annual_period", invoiceAt: unix(days: 300), cents: 24_000)))
        XCTAssertEqual(renewing.events.filter { $0.kind == .refill }.map(\.date), [refill], "only the next refill warns or exports")
        let expected = (1...9).map { utc.date(byAdding: .month, value: $0, to: refill)! }
        XCTAssertEqual(renewing.projected.map(\.date), expected, "monthly until the yearly renewal on day 300")
        XCTAssertTrue(renewing.projected.allSatisfy { $0.kind == .refill && $0.atRisk == nil })
        XCTAssertEqual(planner.timeline([renewing]).filter { $0.kind == .refill }.count, 1)
        XCTAssertEqual(planner.calendarEvents([renewing]).filter { $0.kind == .refill }.count, 10)
        let off = planner.view(eleven(), snapshot: try snapshot(CreditFixtures.elevenLabs(
            reset: unix(days: 20), billing: "annual_period", cancelAt: unix(days: 100), invoiceAt: unix(days: 100))))
        XCTAssertEqual(off.projected.map(\.date), (1...2).map { utc.date(byAdding: .month, value: $0, to: refill)! },
                       "none after renewal is turned off and the plan ends")
        let monthly = planner.view(eleven(), snapshot: try snapshot(CreditFixtures.elevenLabs(reset: unix(days: 20), invoiceAt: unix(days: 20))))
        XCTAssertTrue(monthly.projected.isEmpty, "a monthly plan refills only if it's paid again")
    }
    func testYearlyRefillThatPassedSinceTheReadingMovesOnAMonth() throws {
        let reading = try snapshot(CreditFixtures.elevenLabs(used: 100_000, limit: 120_000, reset: unix(days: -3),
                                                             billing: "annual_period", invoiceAt: unix(days: 300), cents: 24_000),
                                   at: at(days: -10))
        let v = planner.view(eleven(), snapshot: reading)
        let next = utc.date(byAdding: .month, value: 1, to: at(days: -3))!
        XCTAssertEqual(v.lossAt, next); XCTAssertEqual(v.lossWhy, "refills")
        XCTAssertEqual(v.left, 120_000, "the refill happened, so the credits are back")
        XCTAssertTrue(v.facts.contains { $0.label == "Monthly refill" && $0.date == next })
        XCTAssertTrue(v.notes.contains { $0.contains("since the last reading") })
        let monthly = planner.view(eleven(), snapshot: try snapshot(CreditFixtures.elevenLabs(used: 100_000, limit: 120_000,
                                                                                               reset: unix(days: -3)), at: at(days: -10)))
        XCTAssertEqual(monthly.left, 20_000, "a monthly plan's refill depends on its payment, so it isn't assumed")
    }
    func testHistoryKeepsEventsThatHappenedAndDropsOnesThatChanged() throws {
        let a = eleven("A"), b = eleven("B")
        var history = EventHistory()
        let first = planner.view(a, snapshot: try snapshot(CreditFixtures.elevenLabs(reset: unix(days: 1), invoiceAt: unix(days: 1), cents: 2200)))
        let moved = planner.view(b, snapshot: try snapshot(CreditFixtures.elevenLabs(reset: unix(days: 1))))
        XCTAssertTrue(history.record(first.events + moved.events, accounts: ["a", "b"], now: now))
        XCTAssertTrue(history.past.isEmpty)
        // Half a day on, B's refill moved to day 5 before it came.
        let other = planner.view(b, snapshot: try snapshot(CreditFixtures.elevenLabs(reset: unix(days: 5))))
        history.record(first.events + other.events, accounts: ["a", "b"], now: at(days: 0.5))
        XCTAssertTrue(history.past.isEmpty)
        // Two days on: A refilled and charged, and its reading now shows next month.
        let later = SubscriptionPlanner(now: at(days: 2), calendar: utc)
        let next = later.view(a, snapshot: try snapshot(CreditFixtures.elevenLabs(reset: unix(days: 31), invoiceAt: unix(days: 31), cents: 2200),
                                                        at: at(days: 2)))
        history.record(next.events + other.events, accounts: ["a", "b"], now: at(days: 2))
        XCTAssertEqual(Set(history.past.map(\.kind)), [.refill, .charge])
        XCTAssertTrue(history.past.allSatisfy { $0.accountID == "a" && $0.date == self.at(days: 1) && $0.atRisk == nil })
        XCTAssertEqual(history.past.first { $0.kind == .charge }?.charge, 22)
        // Shown on the calendar long after the timeline drops them; never twice.
        let much = SubscriptionPlanner(now: at(days: 20), calendar: utc)
        XCTAssertFalse(much.timeline([next]).contains { $0.date == self.at(days: 1) })
        XCTAssertEqual(much.calendarEvents([next], past: history.past).filter { $0.date == self.at(days: 1) }.count, 2)
        XCTAssertFalse(history.record(next.events + other.events, accounts: ["a", "b"], now: at(days: 2)), "recording again changes nothing")
        // A deleted account's history goes, and nothing is kept past 400 days.
        var deleted = history
        deleted.record([], accounts: ["b"], now: at(days: 2))
        XCTAssertTrue(deleted.past.isEmpty)
        history.record([], accounts: ["a", "b"], now: at(days: 402))
        XCTAssertFalse(history.past.contains { $0.date == self.at(days: 1) })
        XCTAssertEqual(history.past.map { "\($0.accountID) \($0.kind) \(Int($0.date.timeIntervalSince(self.now) / 86400))" },
                       ["b refill 5", "a charge 31", "a refill 31"], "what was coming at the last check has passed too")
    }
    func testEndedPlanAndRetiredAccounts() throws {
        let ended = planner.view(eleven(), snapshot: try snapshot(CreditFixtures.elevenLabs(reset: unix(days: -1), cancelAt: unix(days: -1))))
        XCTAssertTrue(ended.ended); XCTAssertTrue(ended.tag.contains("ended"))
        let retired = planner.view(eleven("Old", group: .retired), snapshot: try snapshot(CreditFixtures.elevenLabs(reset: unix(days: 3))))
        XCTAssertEqual(retired.style, .drained)
        XCTAssertTrue(retired.notes.contains { $0.hasPrefix("Not in the payer order, but not cancelled") })
        XCTAssertTrue(planner.alerts([retired], settings: CreditAlertSettings()).isEmpty)
        XCTAssertTrue(planner.needsYou([retired]).isEmpty)
        var rejected = CreditSnapshot(updatedAt: now, error: "Key rejected (401)")
        rejected.limit = 0
        let broken = planner.view(eleven(), snapshot: rejected, hasKey: true)
        XCTAssertEqual(broken.style, .drained)
        XCTAssertEqual(planner.needsYou([broken]).map(\.reason), [.keyFailed])
        XCTAssertTrue(planner.alerts([broken], settings: CreditAlertSettings()).isEmpty, "a failed reading never alerts")
    }

    // MARK: Prepaid

    func testTopUpsExpireOldestFirst() {
        var a = CreditAccount(id: "api", service: .claudeAPI, label: "API")
        a.topUps = [TopUp(id: "t1", amount: 20, purchased: at(days: -300), expires: at(days: 65)),
                    TopUp(id: "t2", amount: 25, purchased: at(days: -100), expires: at(days: 265))]
        a.manualBalance = 30; a.balanceAsOf = at(days: -1)
        let v = planner.view(a, snapshot: nil)
        XCTAssertEqual(v.events.compactMap(\.atRisk), [5, 25])
        XCTAssertEqual(v.lossAt, at(days: 65)); XCTAssertEqual(v.lossAmount, 5)
        // More than all recorded top-ups: the oldest is still at risk in full.
        a.manualBalance = 80
        XCTAssertEqual(planner.view(a, snapshot: nil).events.compactMap(\.atRisk), [20, 25])
        // Used up: nothing to lose.
        a.manualBalance = 0
        XCTAssertTrue(planner.view(a, snapshot: nil).events.isEmpty)
        XCTAssertNil(planner.view(a, snapshot: nil).lossAt)
        // Unknown balance: up to the whole top-up.
        a.manualBalance = nil
        let unknown = planner.view(a, snapshot: nil)
        XCTAssertEqual(unknown.events.compactMap(\.atRisk), [20, 25])
        XCTAssertEqual(unknown.missing, ["balance"])
        // Same expiry day: neither counts as later than the other.
        a.manualBalance = 30
        a.topUps[1].expires = a.topUps[0].expires
        XCTAssertEqual(planner.view(a, snapshot: nil).events.compactMap(\.atRisk), [20, 25])
    }
    func testOneYearTopUpFromLeapDay() {
        let leap = utc.date(from: DateComponents(year: 2028, month: 2, day: 29))!
        let t = TopUp.oneYear(amount: 10, purchased: leap, calendar: utc)
        XCTAssertEqual(utc.dateComponents([.year, .month, .day], from: t.expires), DateComponents(year: 2029, month: 2, day: 28))
    }
    func testWholeBalanceExpiryAndLiveBalances() throws {
        var codex = CreditAccount(id: "c", service: .codex, label: "ChatGPT")
        codex.balanceExpires = at(days: 1.5)
        var s = CreditSnapshot(updatedAt: now); s.balances = [CreditBalance(unit: "credits", amount: 5000, isMoney: false)]
        let v = planner.view(codex, snapshot: s)
        XCTAssertEqual(v.left, 5000); XCTAssertEqual(v.unit, "credits")
        XCTAssertEqual(v.lossAt, at(days: 1.5)); XCTAssertEqual(v.lossWhy, "expire")
        XCTAssertEqual(planner.needsYou([v]).map(\.reason), [.losing])
        var venice = CreditAccount(id: "v", service: .venice, label: "Venice"); venice.lowBalance = 50
        let vv = planner.view(venice, snapshot: try CreditParser.venice(CreditFixtures.venice, now: now), hasKey: true)
        XCTAssertEqual(vv.left ?? 0, 42.75, accuracy: 0.001); XCTAssertTrue(vv.lowBalance)
        XCTAssertTrue(vv.notes.contains { $0.contains("Bundled credits") })
        let atlas = planner.view(CreditAccount(id: "a", service: .atlasCloud, label: "Atlas"), snapshot: nil)
        XCTAssertEqual(atlas.missing, ["API key"])
    }

    // MARK: Plan dates

    func testPlanDatesRenewEndAndAskForMissingDates() {
        var claude = CreditAccount(id: "cl", service: .claude, label: "Claude Max")
        claude.wantsPlanDate = true; claude.price = 100
        XCTAssertEqual(planner.view(claude, snapshot: nil).missing, ["renewal date"])
        let monthly = ManualPlanDate(date: utc.date(from: DateComponents(year: 2029, month: 10, day: 31))!, cycle: .monthly)
        let v = planner.view(claude, snapshot: nil, plan: monthly)
        XCTAssertTrue(v.missing.isEmpty)
        let renewal = try? XCTUnwrap(v.events.first)
        XCTAssertEqual(renewal?.kind, .renewal); XCTAssertEqual(renewal?.charge, 100)
        XCTAssertEqual(renewal?.date, utc.date(from: DateComponents(year: 2030, month: 1, day: 31)))
        // Renewal day itself is today.
        let today = ManualPlanDate(date: utc.startOfDay(for: now), cycle: .yearly)
        XCTAssertEqual(planner.view(claude, snapshot: nil, plan: today).events.first?.date, utc.startOfDay(for: now))
        // A past end produces no alerts.
        let ended = planner.view(claude, snapshot: nil, plan: ManualPlanDate(date: at(days: -3), cycle: .ends))
        XCTAssertTrue(ended.ended)
        XCTAssertTrue(planner.alerts([ended], settings: CreditAlertSettings()).isEmpty)
        // ChatGPT's own date may renew or end.
        let reported = planner.view(CreditAccount(id: "x", service: .codex, label: "ChatGPT"), snapshot: nil,
                                    plan: ManualPlanDate(date: at(days: 4), cycle: .monthly), planReported: true)
        XCTAssertEqual(reported.facts.first?.label, "Renews or ends")
    }

    // MARK: Alerts

    func testLossAlertsFireOncePerStageTightestFirst() throws {
        let data = CreditFixtures.elevenLabs(used: 10_000, limit: 120_000, reset: unix(days: 1.5))
        var ledger = CreditAlertLedger()
        let first = planner.alerts([planner.view(eleven(), snapshot: try snapshot(data))], settings: CreditAlertSettings())
        XCTAssertEqual(first.count, 1)
        let key = SubscriptionPlanner.dayKey(at(days: 1.5))
        XCTAssertEqual(first[0].id, "account:loss:\(key):2d")
        XCTAssertEqual(first[0].covers, ["account:loss:\(key):7d"])
        ledger.markSent(first)
        XCTAssertTrue(ledger.due(first).isEmpty, "sent once")
        XCTAssertTrue(ledger.wasSent("account:loss:\(key):7d"), "the looser stage isn't sent late")
        // Half a day before: the 1-day stage is new. Timestamps drifting by seconds keep the same ids.
        let later = SubscriptionPlanner(now: at(days: 1), calendar: utc)
        let drift = CreditFixtures.elevenLabs(used: 10_000, limit: 120_000, reset: unix(days: 1.5) + 3)
        let second = ledger.due(later.alerts([later.view(eleven(), snapshot: try snapshot(drift, at: at(days: 1)))], settings: CreditAlertSettings()))
        XCTAssertEqual(second.map(\.id), ["account:loss:\(key):1d"])
        // Too little left to matter, or an old reading: nothing.
        let little = CreditFixtures.elevenLabs(used: 115_000, limit: 120_000, reset: unix(days: 1.5))
        XCTAssertTrue(planner.alerts([planner.view(eleven(), snapshot: try snapshot(little))], settings: CreditAlertSettings()).isEmpty)
        let stale = try snapshot(data, at: at(days: -1))
        XCTAssertTrue(planner.alerts([planner.view(eleven(), snapshot: stale)], settings: CreditAlertSettings()).isEmpty)
        var off = CreditAlertSettings(); off.lossAlerts = false
        XCTAssertTrue(planner.alerts([planner.view(eleven(), snapshot: try snapshot(data))], settings: off).isEmpty)
    }
    func testChargeAndCancelAlerts() throws {
        let charging = try snapshot(CreditFixtures.elevenLabs(reset: unix(days: 20), billing: "annual_period",
                                                             invoiceAt: unix(days: 2.5), cents: 24_000))
        let alerts = planner.alerts([planner.view(eleven(), snapshot: charging)], settings: CreditAlertSettings())
        XCTAssertEqual(alerts.map(\.id), ["account:charge:\(SubscriptionPlanner.dayKey(at(days: 2.5)))"])
        XCTAssertTrue(alerts[0].title.contains("$240.00"))
        let far = try snapshot(CreditFixtures.elevenLabs(reset: unix(days: 20), billing: "annual_period", invoiceAt: unix(days: 4), cents: 100))
        XCTAssertTrue(planner.alerts([planner.view(eleven(), snapshot: far)], settings: CreditAlertSettings()).isEmpty)

        var student = eleven("Student"); student.group = .spare
        student.cancelWindow = CancelWindow(opens: at(days: -1), freeUntil: at(days: 2), costAfter: "$22 / month")
        let s = try snapshot(CreditFixtures.elevenLabs(used: 119_000, reset: unix(days: 2), invoiceAt: unix(days: 2), discounted: true))
        let ids = planner.alerts([planner.view(student, snapshot: s)], settings: CreditAlertSettings()).map(\.id)
        XCTAssertEqual(Set(ids), ["student:cancel-open:\(SubscriptionPlanner.dayKey(at(days: -1)))",
                                  "student:free-ends:\(SubscriptionPlanner.dayKey(at(days: 2)))"])
        let needs = planner.needsYou([planner.view(student, snapshot: s)])
        XCTAssertEqual(needs.first?.reason, .cancelNow)
    }
    func testLowBalanceWarnsAgainOnlyAfterRecovering() throws {
        var a = CreditAccount(id: "v", service: .venice, label: "Venice"); a.lowBalance = 5
        func view(_ usd: Double) -> AccountView {
            var s = CreditSnapshot(updatedAt: now); s.balances = [CreditBalance(unit: "USD", amount: usd, isMoney: true)]
            return planner.view(a, snapshot: s, hasKey: true)
        }
        var ledger = CreditAlertLedger()
        func pass(_ usd: Double) -> [String] {
            let v = view(usd)
            ledger.prune(holding: planner.holding([v]), now: now)
            let due = ledger.due(planner.alerts([v], settings: CreditAlertSettings()))
            ledger.markSent(due)
            return due.map(\.id)
        }
        XCTAssertEqual(pass(4), ["v:low"])
        XCTAssertEqual(pass(3), [])
        XCTAssertEqual(pass(5.2), [], "just above the threshold isn't a recovery")
        XCTAssertEqual(pass(4), [])
        XCTAssertEqual(pass(20), [])
        XCTAssertEqual(pass(4), ["v:low"], "a new drain after a top-up warns again")
    }

    // MARK: Totals

    func testTilesAndTimeline() throws {
        let one = planner.view(eleven("One"), snapshot: try snapshot(CreditFixtures.elevenLabs(used: 20_000, limit: 100_000,
                                                                                               reset: unix(days: 3), cancelAt: unix(days: 3) + 30)))
        let two = planner.view(eleven("Two (yearly)"), snapshot: try snapshot(CreditFixtures.elevenLabs(used: 0, limit: 50_000,
                                                                                                       reset: unix(days: 9), billing: "annual_period")))
        let old = planner.view(eleven("Old", group: .retired), snapshot: try snapshot(CreditFixtures.elevenLabs(reset: unix(days: 1))))
        let tiles = planner.tiles([one, two, old])
        XCTAssertEqual(tiles.map(\.value), ["130,000", "80,000", "50,000", "50,000"])
        XCTAssertEqual(tiles[0].title, "ElevenLabs credits usable now")
        XCTAssertTrue(tiles[1].title.hasPrefix("Spend by") && tiles[1].title.contains("(One ends)"))
        XCTAssertTrue(tiles[2].title.contains("(Two refills)"))
        XCTAssertEqual(planner.timeline([one, two, old]).map(\.date), planner.timeline([one, two, old]).map(\.date).sorted())
    }

    // MARK: Storage and import

    func testAccountStoreKeepsUnreadableEntries() throws {
        var a = CreditAccount(id: "a", service: .atlasCloud, label: "Atlas")
        a.topUps = [TopUp.oneYear(amount: 25, purchased: now, calendar: utc)]
        let data = try XCTUnwrap(CreditAccountStore.encode([a]))
        var items = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [Any])
        items.append(["label": "written by a newer version"])
        let loaded = CreditAccountStore.decode(try JSONSerialization.data(withJSONObject: items))
        XCTAssertEqual(loaded.accounts, [a])
        XCTAssertEqual(loaded.unreadable.count, 1)
        let again = CreditAccountStore.decode(CreditAccountStore.encode(loaded.accounts, unreadable: loaded.unreadable))
        XCTAssertEqual(again.accounts, [a]); XCTAssertEqual(again.unreadable.count, 1)
        // Unknown services and fields from later versions don't lose the account.
        let future = Data(#"[{"id":"f","service":"someday","label":"Future","kind":"newKind","extra":1}]"#.utf8)
        XCTAssertEqual(CreditAccountStore.decode(future).accounts.first?.service, .other)
    }
    func testEnvFileKeys() {
        let text = """
        # comment
        ELEVENLABS_API_KEY="sk_one"
        export ELEVENLABS_API_KEY_2='sk_two' # second
        XI_API_KEY=sk_three # trailing
        OPENAI_API_KEY=sk_other
        ELEVENLABS_VOICE_ID=voice
        ELEVENLABS_API_KEY=sk_one
        """
        XCTAssertEqual(EnvFile.values(in: text, matching: EnvFile.isElevenLabsKey), ["sk_one", "sk_two", "sk_three"])
    }
    func testCancelWindowWorksOnAnyAccountAndWithoutAReading() {
        var claude = CreditAccount(id: "cl", service: .claude, label: "Claude")
        claude.cancelWindow = CancelWindow(opens: at(days: -1), freeUntil: at(days: 2), costAfter: "$20 / month")
        let v = planner.view(claude, snapshot: nil)
        XCTAssertEqual(v.cancelNow, at(days: 2))
        XCTAssertEqual(v.spans.map(\.start), [at(days: -1)])
        XCTAssertEqual(Set(planner.alerts([v], settings: CreditAlertSettings()).map(\.id)),
                       ["cl:cancel-open:\(SubscriptionPlanner.dayKey(at(days: -1)))", "cl:free-ends:\(SubscriptionPlanner.dayKey(at(days: 2)))"])
        // A student plan whose key fails still warns about its free period.
        var student = eleven("Student")
        student.cancelWindow = claude.cancelWindow
        let broken = planner.view(student, snapshot: CreditSnapshot(updatedAt: now, error: "Key rejected (401)"), hasKey: true)
        XCTAssertEqual(planner.alerts([broken], settings: CreditAlertSettings()).count, 2)
        // A charge read from an old reading doesn't warn; one entered by hand does.
        let old = try? snapshot(CreditFixtures.elevenLabs(reset: unix(days: 20), billing: "annual_period", invoiceAt: unix(days: 2), cents: 500),
                                at: at(days: -1))
        XCTAssertTrue(planner.alerts([planner.view(eleven(), snapshot: old)], settings: CreditAlertSettings()).isEmpty)
        var manual = CreditAccount(id: "m", service: .venice, label: "Venice"); manual.price = 18
        let plan = ManualPlanDate(date: utc.startOfDay(for: at(days: 2)), cycle: .monthly)
        let charges = planner.alerts([planner.view(manual, snapshot: nil, plan: plan, hasKey: true)], settings: CreditAlertSettings())
        XCTAssertEqual(charges.map(\.id), ["m:charge:2030-01-12"], "keyed by the entered day, whatever the time zone")
    }
    func testExpiredTopUpsAreGone() {
        var a = CreditAccount(id: "api", service: .claudeAPI, label: "API")
        a.topUps = [TopUp(id: "old", amount: 20, purchased: at(days: -400), expires: at(days: -35)),
                    TopUp(id: "new", amount: 25, purchased: at(days: -10), expires: at(days: 355))]
        a.manualBalance = 30
        let v = planner.view(a, snapshot: nil)
        XCTAssertEqual(v.events.compactMap(\.atRisk), [25], "the expired top-up neither loses money nor shields the new one")
        XCTAssertFalse(v.facts.contains { $0.detail.contains("$20.00 unused") })
    }
    func testSmallTopUpDoesNotHideALargerOne() {
        var a = CreditAccount(id: "p", service: .claudeAPI, label: "API")
        a.topUps = [TopUp(id: "small", amount: 0.5, purchased: at(days: -360), expires: at(days: 0.5)),
                    TopUp(id: "big", amount: 50, purchased: at(days: -359), expires: at(days: 1.5))]
        a.manualBalance = 60
        let ids = planner.alerts([planner.view(a, snapshot: nil)], settings: CreditAlertSettings()).map(\.id)
        XCTAssertEqual(ids, ["p:loss:\(SubscriptionPlanner.dayKey(at(days: 1.5))):2d"])
        // With no balance known, a prepaid account still counts in money.
        a.manualBalance = nil
        XCTAssertEqual(planner.view(a, snapshot: nil).unit, "USD")
    }
    func testReportedDateIsNotRolledForwardAndARenewalDayLastsAllDay() {
        let account = CreditAccount(id: "c", service: .codex, label: "ChatGPT")
        let lapsed = planner.view(account, snapshot: nil, plan: ManualPlanDate(date: at(days: -3), cycle: .monthly), planReported: true)
        XCTAssertEqual(lapsed.facts.first?.label, "Paid until")
        XCTAssertTrue(lapsed.events.isEmpty)
        let ahead = at(days: 4).addingTimeInterval(3600)
        XCTAssertEqual(planner.view(account, snapshot: nil, plan: ManualPlanDate(date: ahead, cycle: .monthly), planReported: true)
            .events.first?.date, ahead, "keeps the reported time")
        // Today's renewal at noon: still due today, so its charge warning isn't lost.
        var paid = CreditAccount(id: "v", service: .venice, label: "Venice"); paid.price = 18
        let today = planner.view(paid, snapshot: nil, plan: ManualPlanDate(date: utc.startOfDay(for: now), cycle: .monthly), hasKey: true)
        XCTAssertEqual(planner.alerts([today], settings: CreditAlertSettings()).map(\.id), ["v:charge:2030-01-10"])
        XCTAssertEqual(planner.needsYou([today]).map(\.reason), [.charge])
    }
    func testDayKeyIsUTC() {
        XCTAssertEqual(SubscriptionPlanner.dayKey(Date(timeIntervalSince1970: 1_894_320_000 - 1)), "2030-01-10")
        XCTAssertEqual(SubscriptionPlanner.dayKey(Date(timeIntervalSince1970: 1_894_320_000)), "2030-01-11")
    }
}
