import Foundation

/// Something that lasts several days, drawn as a band across them: a free period's cancel window.
public struct TimelineSpan: Codable, Equatable, Identifiable {
    public enum Kind: String, Codable { case cancelWindow }
    public let id: String
    public let accountID: String
    public let account: String
    public let kind: Kind
    public let start: Date
    /// The span ends at this moment (the free period ends); its band runs through this day.
    public let end: Date
    public let title: String
}

/// One day of the month grid.
public struct CalendarDay: Equatable, Identifiable {
    public var id: Date { date }
    /// Midnight at the start of the day, in the calendar's time zone.
    public let date: Date
    /// Belongs to the month shown, not a neighbouring one that fills the first or last week.
    public let inMonth: Bool
    public let isToday: Bool
    public let isPast: Bool
    /// Every event on this day, earliest first.
    public let events: [TimelineEvent]
    /// The events drawn as markers; the rest count as `overflow` ("+N").
    public let shown: [TimelineEvent]
    public var overflow: Int { events.count - shown.count }
}

/// The part of a span that falls in one week row: columns 0…6, on a lane so overlapping spans don't collide.
public struct SpanSegment: Equatable, Identifiable {
    public var id: String { spanID + ":\(startColumn)" }
    public let spanID: String
    public let title: String
    public let kind: TimelineSpan.Kind
    public let startColumn: Int
    public let endColumn: Int
    public let lane: Int
    /// The span begins in this row (otherwise it continues from the week before).
    public let startsHere: Bool
    /// The span ends in this row (otherwise it continues into the week after).
    public let endsHere: Bool
}

public struct CalendarWeek: Equatable, Identifiable {
    public var id: Date { days[0].date }
    public let days: [CalendarDay]
    public let segments: [SpanSegment]
    public var lanes: Int { (segments.map(\.lane).max() ?? -1) + 1 }
}

/// Lays out the timeline on a month calendar. Pure: the clock and calendar (the user's local one) are passed in.
public enum TimelineCalendar {
    /// The weeks showing `month`: from the week holding its 1st to the week holding its last day, each starting on the
    /// calendar's first weekday, with events placed on their local day and spans cut into week segments.
    public static func month(_ month: Date, events: [TimelineEvent], spans: [TimelineSpan], now: Date,
                             calendar: Calendar, maxMarkers: Int = 3) -> [CalendarWeek] {
        guard let interval = calendar.dateInterval(of: .month, for: month) else { return [] }
        let first = interval.start
        let last = calendar.date(byAdding: .day, value: -1, to: interval.end)!
        let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        let gridStart = calendar.date(byAdding: .day, value: -lead, to: first)!
        // Each day counted from the grid's start and snapped to its midnight, so a day without one (daylight saving
        // starting at midnight) doesn't shift every later day.
        var index = 0
        func dayAt(_ i: Int) -> Date { calendar.startOfDay(for: calendar.date(byAdding: .day, value: i, to: gridStart)!) }
        var day = dayAt(0)
        let byDay = Dictionary(grouping: events) { calendar.startOfDay(for: $0.date) }
        let today = calendar.startOfDay(for: now)
        var weeks: [CalendarWeek] = []
        repeat {
            var days: [CalendarDay] = []
            for _ in 0..<7 {
                let list = (byDay[day] ?? []).sorted { ($0.date, $0.id) < ($1.date, $1.id) }
                // Room for maxMarkers; with more, one slot becomes "+N".
                let shown = list.count > maxMarkers ? Array(list.prefix(max(0, maxMarkers - 1))) : list
                days.append(CalendarDay(date: day, inMonth: calendar.isDate(day, equalTo: first, toGranularity: .month),
                                        isToday: day == today, isPast: day < today, events: list, shown: shown))
                index += 1
                day = dayAt(index)
            }
            weeks.append(CalendarWeek(days: days, segments: segments(spans, week: days.map(\.date), calendar: calendar)))
        } while day <= last
        return weeks
    }

    /// The spans crossing one week row, each on the lowest lane free across its columns.
    public static func segments(_ spans: [TimelineSpan], week: [Date], calendar: Calendar) -> [SpanSegment] {
        guard let weekStart = week.first, let weekEnd = week.last else { return [] }
        var lanes: [[ClosedRange<Int>]] = []
        var result: [SpanSegment] = []
        for span in spans.sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }) {
            // A span ending exactly at midnight is over before that day starts.
            let startDay = calendar.startOfDay(for: span.start)
            let endDay = max(startDay, calendar.startOfDay(for: span.end.addingTimeInterval(-1)))
            guard endDay >= startDay, startDay <= weekEnd, endDay >= weekStart else { continue }
            let from = week.firstIndex(of: max(startDay, weekStart)) ?? 0
            let to = week.firstIndex(of: min(endDay, weekEnd)) ?? 6
            let columns = from...to
            let lane = lanes.firstIndex { taken in !taken.contains { $0.overlaps(columns) } } ?? lanes.count
            if lane == lanes.count { lanes.append([]) }
            lanes[lane].append(columns)
            result.append(SpanSegment(spanID: span.id, title: span.title, kind: span.kind, startColumn: from, endColumn: to,
                                      lane: lane, startsHere: startDay >= weekStart, endsHere: endDay <= weekEnd))
        }
        return result
    }

    /// The events on one local day, earliest first.
    public static func events(on day: Date, in events: [TimelineEvent], calendar: Calendar) -> [TimelineEvent] {
        events.filter { calendar.isDate($0.date, inSameDayAs: day) }.sorted { $0.date < $1.date }
    }

    /// When an event is over: a day entered by hand (a renewal date) lasts until that day ends.
    public static func end(of event: TimelineEvent, calendar: Calendar) -> Date {
        guard event.day != nil else { return event.date }
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: event.date)) ?? event.date
    }
    public static func over(_ event: TimelineEvent, now: Date, calendar: Calendar) -> Bool { end(of: event, calendar: calendar) <= now }

    /// The next `count` events from now on: the short agenda shown when no day is selected.
    public static func agenda(_ events: [TimelineEvent], now: Date, calendar: Calendar, count: Int = 5) -> [TimelineEvent] {
        Array(events.filter { !over($0, now: now, calendar: calendar) }.sorted { $0.date < $1.date }.prefix(count))
    }

    /// Not over and due within a week: shown with the "soon" emphasis.
    public static func soon(_ event: TimelineEvent, now: Date, calendar: Calendar) -> Bool {
        !over(event, now: now, calendar: calendar) && event.date.timeIntervalSince(now) < 7 * 86400
    }
}
