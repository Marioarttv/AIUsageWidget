import XCTest
@testable import UsageCore

final class TimelineCalendarTests: XCTestCase {
    /// A local calendar east of UTC whose weeks start on Monday, so day edges and week starts show up.
    var local: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        c.firstWeekday = 2
        return c
    }
    func day(_ y: Int, _ m: Int, _ d: Int) -> Date { local.date(from: DateComponents(year: y, month: m, day: d))! }
    func utc(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    func event(_ id: String, _ date: Date, _ kind: TimelineEvent.Kind = .refill) -> TimelineEvent {
        TimelineEvent(id: id, accountID: "a", account: "A", service: .elevenLabs, date: date, kind: kind, title: id, style: .monthly)
    }
    func span(_ id: String, _ start: Date, _ end: Date) -> TimelineSpan {
        TimelineSpan(id: id, accountID: id, account: id, kind: .cancelWindow, start: start, end: end, title: id)
    }
    let now = ISO8601DateFormatter().date(from: "2026-12-10T12:00:00Z")!

    func testMonthBoundariesAndWeekStart() {
        // February 2027 starts on a Monday and has exactly four weeks.
        let feb = TimelineCalendar.month(day(2027, 2, 10), events: [], spans: [], now: now, calendar: local)
        XCTAssertEqual(feb.count, 4)
        XCTAssertEqual(feb[0].days[0].date, day(2027, 2, 1))
        XCTAssertTrue(feb.allSatisfy { $0.days.allSatisfy(\.inMonth) })
        // December 2026 starts on a Tuesday: the first row begins on Monday 30 Nov; the last ends on Sunday 3 Jan.
        let dec = TimelineCalendar.month(day(2026, 12, 1), events: [], spans: [], now: now, calendar: local)
        XCTAssertEqual(dec.count, 5)
        XCTAssertEqual(dec[0].days[0].date, day(2026, 11, 30))
        XCTAssertFalse(dec[0].days[0].inMonth)
        XCTAssertEqual(dec[4].days[6].date, day(2027, 1, 3))
        XCTAssertFalse(dec[4].days[6].inMonth)
        XCTAssertEqual(dec.flatMap(\.days).filter(\.isToday).map(\.date), [day(2026, 12, 10)])
        XCTAssertTrue(dec[0].days[0].isPast)
        XCTAssertFalse(dec[1].days[4].isPast, "today isn't past")
    }

    func testEventsLandOnTheirLocalDay() {
        // 23:30 UTC on 31 Dec is already 1 Jan in Berlin.
        let late = event("late", utc("2026-12-31T23:30:00Z"))
        let dec = TimelineCalendar.month(day(2026, 12, 1), events: [late], spans: [], now: now, calendar: local)
        let days = dec.flatMap(\.days)
        XCTAssertEqual(days.first { $0.date == day(2027, 1, 1) }?.events.map(\.id), ["late"])
        XCTAssertEqual(days.first { $0.date == day(2026, 12, 31) }?.events, [])
        XCTAssertEqual(TimelineCalendar.events(on: day(2027, 1, 1), in: [late], calendar: local).map(\.id), ["late"])
    }

    func testSeveralEventsOnOneDayOverflow() {
        let base = utc("2026-12-15T08:00:00Z")
        let five = (0..<5).map { event("e\($0)", base.addingTimeInterval(Double($0) * 60)) }
        let crowded = TimelineCalendar.month(day(2026, 12, 1), events: five, spans: [], now: now, calendar: local)
            .flatMap(\.days).first { $0.date == day(2026, 12, 15) }!
        XCTAssertEqual(crowded.shown.map(\.id), ["e0", "e1"])
        XCTAssertEqual(crowded.overflow, 3, "two markers and +3 fill the three slots")
        let three = TimelineCalendar.month(day(2026, 12, 1), events: Array(five.prefix(3)), spans: [], now: now, calendar: local)
            .flatMap(\.days).first { $0.date == day(2026, 12, 15) }!
        XCTAssertEqual(three.shown.count, 3); XCTAssertEqual(three.overflow, 0)
    }

    func testSpanCrossesWeeksAndMonths() {
        // Opens 00:30 on Fri 11 Dec (Berlin), ends 00:30 on Mon 11 Jan.
        let window = span("w", utc("2026-12-10T23:30:00Z"), utc("2027-01-10T23:30:00Z"))
        let dec = TimelineCalendar.month(day(2026, 12, 1), events: [], spans: [window], now: now, calendar: local)
        XCTAssertEqual(dec[1].segments, [SpanSegment(spanID: "w", title: "w", kind: .cancelWindow, startColumn: 4, endColumn: 6, lane: 0,
                                                     startsHere: true, endsHere: false)])
        XCTAssertTrue(dec[0].segments.isEmpty)
        XCTAssertEqual(dec[2].segments.map { [$0.startColumn, $0.endColumn] }, [[0, 6]])
        XCTAssertEqual(dec[4].segments.first?.endsHere, false)
        let jan = TimelineCalendar.month(day(2027, 1, 1), events: [], spans: [window], now: now, calendar: local)
        let last = jan.first { $0.days[0].date == day(2027, 1, 11) }!
        XCTAssertEqual(last.segments.map { [$0.startColumn, $0.endColumn] }, [[0, 0]])
        XCTAssertEqual(last.segments.first?.endsHere, true)
        XCTAssertFalse(last.segments.first!.startsHere)
        XCTAssertTrue(jan.last!.segments.isEmpty)
    }

    func testOverlappingSpansTakeSeparateLanes() {
        let week = (14...20).map { day(2026, 12, $0) }
        let a = span("a", day(2026, 12, 14), day(2026, 12, 17))
        let b = span("b", day(2026, 12, 16), day(2026, 12, 25))
        let c = span("c", day(2026, 12, 19), day(2026, 12, 19))
        let segments = TimelineCalendar.segments([b, c, a], week: week, calendar: local)
        XCTAssertEqual(segments.map(\.spanID), ["a", "b", "c"])
        XCTAssertEqual(segments.map(\.lane), [0, 1, 0], "c fits beside a on the first lane")
        XCTAssertEqual(segments[1].endColumn, 6); XCTAssertFalse(segments[1].endsHere)
        XCTAssertTrue(TimelineCalendar.segments([span("x", day(2026, 12, 21), day(2026, 12, 22))], week: week, calendar: local).isEmpty)
    }

    func testAgendaAndSoon() {
        let events = [event("past", now.addingTimeInterval(-3600)), event("a", now.addingTimeInterval(3600)),
                      event("b", now.addingTimeInterval(86400 * 8))] + (1...6).map { event("x\($0)", now.addingTimeInterval(Double($0) * 7200)) }
        XCTAssertEqual(TimelineCalendar.agenda(events, now: now, calendar: local).map(\.id), ["a", "x1", "x2", "x3", "x4"])
        XCTAssertTrue(TimelineCalendar.soon(event("s", now.addingTimeInterval(86400 * 6.9)), now: now, calendar: local))
        XCTAssertFalse(TimelineCalendar.soon(event("s", now.addingTimeInterval(86400 * 7)), now: now, calendar: local))
        XCTAssertFalse(TimelineCalendar.soon(event("s", now.addingTimeInterval(-1)), now: now, calendar: local))
        // A renewal day entered by hand stays upcoming until that day is over.
        var renewal = event("renewal", local.startOfDay(for: now), .renewal); renewal.day = "2026-12-10"
        XCTAssertEqual(TimelineCalendar.agenda([renewal], now: now, calendar: local).map(\.id), ["renewal"])
        XCTAssertTrue(TimelineCalendar.soon(renewal, now: now, calendar: local))
        XCTAssertTrue(TimelineCalendar.over(renewal, now: day(2026, 12, 11), calendar: local))
    }

    func testDaylightSavingStartingAtMidnight() {
        // Chile moves its clocks forward at midnight on Sunday 6 Sep 2026: that day starts at 01:00.
        var chile = Calendar(identifier: .gregorian)
        chile.timeZone = TimeZone(identifier: "America/Santiago")!
        chile.firstWeekday = 2
        let noon = chile.date(from: DateComponents(year: 2026, month: 9, day: 20, hour: 12))!
        let weeks = TimelineCalendar.month(noon, events: [event("e", noon)], spans: [span("s", noon, noon.addingTimeInterval(86400))],
                                           now: noon, calendar: chile)
        let days = weeks.flatMap(\.days)
        XCTAssertTrue(days.allSatisfy { $0.date == chile.startOfDay(for: $0.date) })
        XCTAssertEqual(days.filter(\.inMonth).count, 30)
        XCTAssertEqual(days.first { $0.isToday }?.events.map(\.id), ["e"])
        let row = weeks.first { $0.days.contains { $0.isToday } }!
        XCTAssertEqual(row.segments.map { [$0.startColumn, $0.endColumn] }, [[6, 6]], "ends at noon the next day, in the next row")
    }

    func testSpanEndingAtMidnightStopsTheDayBefore() {
        let week = (14...20).map { day(2026, 12, $0) }
        let segments = TimelineCalendar.segments([span("m", day(2026, 12, 15), day(2026, 12, 18))], week: week, calendar: local)
        XCTAssertEqual(segments.map { [$0.startColumn, $0.endColumn] }, [[1, 3]])
    }
}
